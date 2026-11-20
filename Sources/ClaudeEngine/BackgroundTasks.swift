import Foundation

public struct BackgroundTask: Sendable, Hashable, Identifiable {
  public struct Usage: Sendable, Hashable {
    public let totalTokens: Int
    public let toolUses: Int
    public let durationMs: Int
  }

  public let id: String
  /// local_agent, local_bash, local_workflow, monitor and others.
  public internal(set) var type: String?
  public internal(set) var description: String
  public internal(set) var toolUseId: String?
  public internal(set) var parentTaskId: String?
  public internal(set) var subagentType: String?
  public internal(set) var workflowName: String?
  /// pending, running, paused, completed, failed, killed or stopped.
  public internal(set) var status = "running"
  public internal(set) var isBackground = false
  public internal(set) var lastToolName: String?
  public internal(set) var usage: Usage?
  public internal(set) var summary: String?
  public internal(set) var error: String?
  public internal(set) var outputFile: String?
}

/// Tasks running beside the conversation, rebuilt from the `system/task_*` and
/// `background_tasks_changed` messages: agents, Bash commands, monitors and workflows.
public struct BackgroundTasks: Sendable {
  public private(set) var tasks: [BackgroundTask] = []

  public init() {}

  public var running: [BackgroundTask] { tasks.filter { ["pending", "running", "paused"].contains($0.status) } }

  /// Feeds one message. Returns true when `tasks` changed.
  @discardableResult
  public mutating func apply(_ message: Message) -> Bool {
    guard case .system(let subtype) = message.kind else { return false }
    let raw = message.raw

    switch subtype {
    case "background_tasks_changed":
      for entry in raw["tasks"]?.array ?? [] {
        guard let id = entry["task_id"]?.string else { continue }
        update(id) { task in
          task.type = entry["task_type"]?.string ?? task.type
          task.description = entry["description"]?.string ?? task.description
          task.subagentType = entry["subagent_type"]?.string ?? task.subagentType
          task.parentTaskId = entry["parent_task_id"]?.string ?? task.parentTaskId
          task.isBackground = true
        }
      }
      return true
    case "task_started":
      guard let id = raw["task_id"]?.string else { return false }
      update(id) { task in
        task.type = raw["task_type"]?.string ?? task.type
        task.description = raw["description"]?.string ?? task.description
        task.toolUseId = raw["tool_use_id"]?.string ?? task.toolUseId
        task.parentTaskId = raw["parent_task_id"]?.string ?? task.parentTaskId
        task.subagentType = raw["subagent_type"]?.string ?? task.subagentType
        task.workflowName = raw["workflow_name"]?.string ?? task.workflowName
        task.isBackground = raw["is_backgrounded"]?.bool ?? task.isBackground
      }
      return true
    case "task_progress":
      guard let id = raw["task_id"]?.string else { return false }
      update(id) { task in
        task.description = raw["description"]?.string ?? task.description
        task.lastToolName = raw["last_tool_name"]?.string ?? task.lastToolName
        task.summary = raw["summary"]?.string ?? task.summary
        task.usage = Self.usage(raw["usage"]) ?? task.usage
      }
      return true
    case "task_updated":
      guard let id = raw["task_id"]?.string, let patch = raw["patch"] else { return false }
      update(id) { task in
        task.status = patch["status"]?.string ?? task.status
        task.description = patch["description"]?.string ?? task.description
        task.error = patch["error"]?.string ?? task.error
        task.isBackground = patch["is_backgrounded"]?.bool ?? task.isBackground
      }
      return true
    case "task_notification":
      guard let id = raw["task_id"]?.string else { return false }
      update(id) { task in
        task.status = raw["status"]?.string ?? task.status
        task.summary = raw["summary"]?.string ?? task.summary
        task.outputFile = raw["output_file"]?.string ?? task.outputFile
        task.usage = Self.usage(raw["usage"]) ?? task.usage
      }
      return true
    default:
      return false
    }
  }

  private mutating func update(_ id: String, _ change: (inout BackgroundTask) -> Void) {
    if let index = tasks.firstIndex(where: { $0.id == id }) {
      change(&tasks[index])
      return
    }

    var task = BackgroundTask(id: id, description: "")
    change(&task)
    tasks.append(task)
  }

  private static func usage(_ value: JSONValue?) -> BackgroundTask.Usage? {
    guard let value, let totalTokens = value["total_tokens"]?.int else { return nil }
    return BackgroundTask.Usage(totalTokens: totalTokens, toolUses: value["tool_uses"]?.int ?? 0, durationMs: value["duration_ms"]?.int ?? 0)
  }
}
