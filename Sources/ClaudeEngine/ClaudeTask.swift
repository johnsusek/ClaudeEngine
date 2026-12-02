import Foundation

/// Work a tool call started that the CLI tracks beside the turn: a subagent, a background Bash command, a monitor or a workflow.
/// Agent tool calls are always tasks; other calls become one when the CLI reports `task_started`.
public struct ClaudeTask: Sendable, Identifiable {
  /// A task type. Open-ended so a type added by a newer CLI still reads.
  public struct Kind: RawRepresentable, Sendable, Hashable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let agent = Kind(rawValue: "local_agent")
    public static let bash = Kind(rawValue: "local_bash")
    public static let workflow = Kind(rawValue: "local_workflow")
    public static let monitor = Kind(rawValue: "monitor")
  }

  /// A task status. Open-ended so a status added by a newer CLI still reads.
  public struct Status: RawRepresentable, Sendable, Hashable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let pending = Status(rawValue: "pending")
    public static let running = Status(rawValue: "running")
    public static let paused = Status(rawValue: "paused")
    public static let completed = Status(rawValue: "completed")
    public static let failed = Status(rawValue: "failed")
    public static let killed = Status(rawValue: "killed")
    public static let stopped = Status(rawValue: "stopped")

    public var isActive: Bool { [.pending, .running, .paused].contains(self) }
  }

  public struct Usage: Sendable, Hashable {
    public let totalTokens: Int
    public let toolUses: Int
    public let durationMs: Int
  }

  /// The Agent tool_use id for agents, which their messages carry as `parent_tool_use_id`; the CLI's task id for everything else.
  public let id: String
  public internal(set) var toolUseId: String?
  /// The CLI's id, for `stopTask` and `taskOutput`. An agent's task id is its agent id.
  public internal(set) var taskId: String?
  /// The `id` of the task that started this one, for nested agents.
  public internal(set) var parentId: String?
  public internal(set) var kind: Kind?
  public internal(set) var description = ""
  public internal(set) var prompt: String?
  public internal(set) var subagentType: String?
  public internal(set) var workflowName: String?
  public internal(set) var status = Status.running
  public internal(set) var isBackground = false
  public internal(set) var lastToolName: String?
  public internal(set) var usage: Usage?
  /// The final report, or the error when a foreground agent failed.
  public internal(set) var summary: String?
  public internal(set) var error: String?
  public internal(set) var outputFile: String?
  /// The subagent's messages, for agents.
  public internal(set) var messages: [Message] = []
  /// The date on the Agent call's frame. For other tasks, whose frames carry no date, the last dated frame before the task appeared.
  public internal(set) var startedAt: Date?
  /// `end_time` from `task_updated` when the CLI sends it, else the date on the frame that ended the task
  /// or the last dated frame before it. Nil while the task is active.
  public internal(set) var endedAt: Date?

  public var duration: Duration? { Duration(from: startedAt, to: endedAt) }
}

extension ClaudeTask {
  /// A task that stopped being active ended at `date` unless the CLI gave its end time; an active one has no end.
  mutating func settleEnd(at date: Date?) {
    endedAt = status.isActive ? nil : endedAt ?? date
  }
}

extension Transcript {
  /// Folds a `system/task_*` or `background_tasks_changed` frame into `tasks`.
  mutating func applyTaskFrame(_ subtype: String, _ raw: JSONValue) {
    switch subtype {
    case "background_tasks_changed":
      for entry in raw["tasks"]?.array ?? [] {
        let parentId = parentTaskId(entry)
        updateTask(taskId: entry["task_id"]?.string) { task in
          task.kind = entry["task_type"]?.string.map(ClaudeTask.Kind.init) ?? task.kind
          task.description = entry["description"]?.string ?? task.description
          task.subagentType = entry["subagent_type"]?.string ?? task.subagentType
          task.parentId = parentId ?? task.parentId
          task.isBackground = true
        }
      }
    case "task_started":
      let parentId = parentTaskId(raw)
      updateTask(taskId: raw["task_id"]?.string, toolUseId: raw["tool_use_id"]?.string) { task in
        task.kind = raw["task_type"]?.string.map(ClaudeTask.Kind.init) ?? task.kind
        task.description = raw["description"]?.string ?? task.description
        task.prompt = raw["prompt"]?.string ?? task.prompt
        task.parentId = parentId ?? task.parentId
        task.subagentType = raw["subagent_type"]?.string ?? task.subagentType
        task.workflowName = raw["workflow_name"]?.string ?? task.workflowName
        task.isBackground = raw["is_backgrounded"]?.bool ?? task.isBackground
        task.status = .running
        task.endedAt = nil
      }
    case "task_progress":
      updateTask(taskId: raw["task_id"]?.string, toolUseId: raw["tool_use_id"]?.string) { task in
        task.description = raw["description"]?.string ?? task.description
        task.lastToolName = raw["last_tool_name"]?.string ?? task.lastToolName
        task.summary = raw["summary"]?.string.map(agentReport) ?? task.summary
        task.usage = Self.taskUsage(raw["usage"]) ?? task.usage
      }
    case "task_updated":
      guard let patch = raw["patch"] else { return }
      updateTask(taskId: raw["task_id"]?.string) { task in
        task.status = patch["status"]?.string.map(ClaudeTask.Status.init) ?? task.status
        task.endedAt = patch["end_time"]?.number.map { Date(timeIntervalSince1970: $0 / 1000) } ?? task.endedAt
        task.description = patch["description"]?.string ?? task.description
        task.error = patch["error"]?.string ?? task.error
        task.isBackground = patch["is_backgrounded"]?.bool ?? task.isBackground
      }
    case "task_notification":
      updateTask(taskId: raw["task_id"]?.string, toolUseId: raw["tool_use_id"]?.string) { task in
        task.status = raw["status"]?.string.map(ClaudeTask.Status.init) ?? task.status
        task.summary = raw["summary"]?.string.map(agentReport) ?? task.summary
        task.outputFile = raw["output_file"]?.string ?? task.outputFile
        task.usage = Self.taskUsage(raw["usage"]) ?? task.usage
      }
    default:
      break
    }
  }

  /// Finds the task by its Agent tool_use id or its task id, creating it when neither matches.
  private mutating func updateTask(taskId: String?, toolUseId: String? = nil, _ change: (inout ClaudeTask) -> Void) {
    guard let key = taskId ?? toolUseId else { return }

    // background_tasks_changed can name an agent before task_started links its task id to the Agent call.
    // task_started repeats everything that entry held, so it is dropped in favor of the call's entry.
    if let toolUseId, let early = tasks.firstIndex(where: { $0.id == taskId && $0.toolUseId == nil }), tasks.contains(where: { $0.id == toolUseId }) {
      tasks.remove(at: early)
    }

    guard let index = tasks.firstIndex(where: { $0.id == toolUseId || ($0.taskId != nil && $0.taskId == taskId) }) else {
      var task = ClaudeTask(id: key, toolUseId: toolUseId, taskId: taskId, startedAt: toolUseId.flatMap(toolCall)?.startedAt ?? latestDate)
      change(&task)
      task.settleEnd(at: latestDate)
      tasks.append(task)
      return
    }

    tasks[index].toolUseId = toolUseId ?? tasks[index].toolUseId
    tasks[index].taskId = taskId ?? tasks[index].taskId
    change(&tasks[index])
    tasks[index].settleEnd(at: latestDate)
  }

  private func parentTaskId(_ raw: JSONValue) -> String? {
    guard let parent = raw["parent_task_id"]?.string else { return nil }
    return tasks.first { $0.taskId == parent }?.id ?? parent
  }

  private static func taskUsage(_ value: JSONValue?) -> ClaudeTask.Usage? {
    guard let value, let totalTokens = value["total_tokens"]?.int else { return nil }
    return ClaudeTask.Usage(totalTokens: totalTokens, toolUses: value["tool_uses"]?.int ?? 0, durationMs: value["duration_ms"]?.int ?? 0)
  }
}
