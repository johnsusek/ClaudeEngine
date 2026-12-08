import Foundation

/// The lines a file tool added and removed.
public struct LineDelta: Sendable, Hashable {
  public let added: Int
  public let removed: Int

  /// Counts the `+` and `-` lines of `patchLines(output)`. Nil for output with no patch.
  init?(output: JSONValue?) {
    guard let lines = patchLines(output) else { return nil }

    added = lines.count { $0.hasPrefix("+") }
    removed = lines.count { $0.hasPrefix("-") }
  }
}

/// An Edit or Write tool output's `structuredPatch` as diff lines, with a hunk header before each hunk, which gives the hunk's line numbers.
/// A created file has an empty patch, so its content's lines come back as added lines. Nil for output with no patch.
public func patchLines(_ output: JSONValue?) -> [String]? {
  guard let hunks = output?["structuredPatch"]?.array else { return nil }

  if hunks.isEmpty, output?["type"]?.string == "create", let content = output?["content"]?.string, !content.isEmpty {
    // Split bytes, not characters: "\r\n" is one Character, which would hide the newline in it.
    var lines = content.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false).map { "+" + String(decoding: $0, as: UTF8.self) }

    if lines.last == "+" { lines.removeLast() }

    return lines
  }

  return hunks.flatMap { hunk in
    let lines = hunk["lines"]?.array?.compactMap(\.string) ?? []
    guard let oldStart = hunk["oldStart"]?.int, let oldLines = hunk["oldLines"]?.int, let newStart = hunk["newStart"]?.int, let newLines = hunk["newLines"]?.int else { return lines }

    return ["@@ -\(oldStart),\(oldLines) +\(newStart),\(newLines) @@"] + lines
  }
}

/// A tool_use block paired with its tool_result.
public struct ToolCall: Sendable, Identifiable {
  public enum Status: String, Sendable {
    case running, completed, failed
  }

  public let id: String
  public let name: String
  public let input: JSONValue
  /// The Agent tool_use id when a subagent made this call.
  public let parentToolUseId: String?
  public internal(set) var result: [ContentBlock]?
  public internal(set) var isError = false
  /// The tool's structured output (`tool_use_result`), when it sends one.
  public internal(set) var output: JSONValue?
  /// Lines added and removed, once an Edit or Write has succeeded.
  public internal(set) var lineDelta: LineDelta?
  /// The date on the frame that made the call.
  public internal(set) var startedAt: Date?
  /// The date on the frame that carried the result.
  public internal(set) var endedAt: Date?
  /// What the CLI says kept the call from running to its end: `user-rejected`, `permission-rule`, `automode-blocked`,
  /// `automode-unavailable`, `automode-parsing-error`, `interrupted` or `cancelled`. Nil for a call that ran.
  public internal(set) var nonExecution: String?
  /// The `_meta` the call's MCP tool returned with its result.
  public internal(set) var meta: JSONValue?

  public var status: Status { result == nil ? .running : isError ? .failed : .completed }
  public var duration: Duration? { Duration(from: startedAt, to: endedAt) }
}

extension ToolCall {
  public enum Halt: Sendable {
    /// Refused before it ran: by the user, a rule, a hook or the auto mode classifier.
    case denied
    /// Interrupted, or cancelled before it ran.
    case stopped
  }

  /// Why a failed call did not run to its end. Nil for a call that ran and failed.
  public var halt: Halt? {
    guard isError, let nonExecution else { return nil }

    // A call the user stopped while it ran is recorded as `user-rejected`, like a refusal at the prompt.
    if nonExecution == "interrupted" || nonExecution == "cancelled" || (nonExecution == "user-rejected" && EnglishMarkers.isStopWhileRunning(result?.text ?? "")) { return .stopped }

    return .denied
  }
}

/// A subagent's final report, handed back as a prompt whose `origin` says `handback`.
public struct Handback: Sendable, Hashable {
  /// The agent's task id, which `ClaudeTask.taskId` holds.
  public let agentId: String
  /// The report as the agent wrote it, without the CLI's framing. Empty in transcripts of CLIs that kept no report apart, 2.1.295 and earlier.
  public let report: String

  init?(origin: JSONValue?) {
    guard origin?["handback"]?.bool == true, let agentId = origin?["senderTaskId"]?.string else { return nil }

    self.agentId = agentId
    report = origin?["handbackReportText"]?.string ?? ""
  }
}

/// One piece of a turn's main-thread content.
public struct TurnItem: Sendable, Hashable, Identifiable {
  public enum Content: Sendable, Hashable {
    /// A text block as the model wrote it, which can be empty or only whitespace.
    case text(String)
    /// A thinking block. The text is empty when the CLI kept only its signature.
    case thinking(String)
    /// An id into `Transcript.toolCalls`.
    case toolCall(String)
    /// A prompt the CLI took while the turn was running, where it came from when the CLI says (`human`, `task_notification` and others),
    /// and the report it hands back when a subagent sent it.
    case prompt([ContentBlock], origin: String?, handback: Handback? = nil)
    /// `system/compact_boundary`: the CLI summarized the conversation before this point. `trigger` is `manual` or `auto`.
    case compaction(trigger: String?)
    /// A line the CLI wrote for the user, not the model: its `system` subtype or record type, one of `Transcript.noticeTypes`, and the whole line.
    case notice(String, line: JSONValue)
  }

  /// The tool_use id for a tool call; otherwise the message's uuid and the block's index, which a reload from disk keeps.
  public let id: String
  public let content: Content
}

/// The main-thread frames from a turn's start through its result.
/// A turn opens on the first init, assistant or user frame after the previous result.
public struct Turn: Sendable, Identifiable {
  public enum Status: String, Sendable {
    /// `ended` is a turn closed without a result frame, as every turn loaded from history is, or one the host interrupted, whose
    /// error result reports the stop rather than a failure.
    case running, completed, failed, ended
  }

  public let id: Int
  /// The prompt that opened the turn. Live sessions have it only with `replayUserMessages`,
  /// and not for turns a finished background task started.
  public internal(set) var prompt: [ContentBlock]?
  /// Where the prompt came from when the CLI records it: `human`, `task_notification`, `scheduled`, `peer` and others.
  public internal(set) var origin: String?
  /// The report the prompt hands back when a subagent sent it.
  public internal(set) var handback: Handback?
  /// The permission mode the turn started in: the one the init or last status frame reported, or the one a saved prompt records.
  public internal(set) var permissionMode: PermissionMode?
  /// Indices into `Transcript.messages`.
  public internal(set) var messageRange: Range<Int>
  /// Main-thread tool calls in order, as ids into `Transcript.toolCalls`.
  public internal(set) var toolCallIds: [String] = []
  /// What Claude wrote and did on the main thread, in order: one item per assistant content block.
  public internal(set) var items: [TurnItem] = []
  public internal(set) var result: ResultMessage?
  /// The date on the turn's first dated frame, which is the prompt when the session replays user messages.
  public internal(set) var startedAt: Date?
  var lastFrameAt: Date?
  /// The `system/turn_duration` line the CLI writes when a turn stops.
  var loggedDuration: Duration?
  var isEnded = false
  var isInterrupted = false

  public var status: Status {
    if isInterrupted, result?.isError != false { return .ended }

    return result.map { $0.isError ? .failed : .completed } ?? (isEnded ? .ended : .running)
  }

  /// How long the turn took: the result frame's `durationMs`, else the CLI's `turn_duration` line, else the span of its dated frames
  /// for a turn that ended without either. Nil while the turn runs.
  public var duration: Duration? {
    if let result { return .milliseconds(result.durationMs) }

    if let loggedDuration { return loggedDuration }

    return isEnded ? Duration(from: startedAt, to: lastFrameAt) : nil
  }
}

extension Duration {
  /// The time between two dates, to the millisecond. Nil when either is missing.
  init?(from start: Date?, to end: Date?) {
    guard let start, let end else { return nil }

    self = .milliseconds(Int64((end.timeIntervalSince(start) * 1000).rounded()))
  }
}

/// Splits the message stream into the main thread and one thread per subagent,
/// groups the main thread into turns, pairs every tool call with its result and tracks tasks.
/// Stream events are skipped; feed them to a renderer directly.
public struct Transcript: Sendable {
  /// The `system` subtypes and record types that become `TurnItem.Content.notice`: a failed API request the CLI retried, a note such as
  /// an idle compaction, what a local slash command printed, a pull request the session opened, a switch to another model, the CLI's
  /// own notifications, and transcript writes a full disk lost.
  public static let noticeTypes: Set = ["api_error", "informational", "local_command", "pr-link", "model_fallback", "model_consent_fallback", "model_refusal_fallback", "model_refusal_no_fallback", "notification", "session_writes_lost"]

  public private(set) var messages: [Message] = []
  public private(set) var turns: [Turn] = []
  /// Every tool call in the session, subagents' included.
  public private(set) var toolCalls: [ToolCall] = []
  /// Agents, background Bash commands, monitors and workflows.
  public internal(set) var tasks: [ClaudeTask] = []
  private var toolCallIndex: [String: Int] = [:]
  /// The permission mode in force, which the next turn starts in.
  private var permissionMode: PermissionMode?
  /// The date on the newest dated frame of any thread, which stands in for frames that carry none.
  var latestDate: Date?
  private var turnIsOpen: Bool { turns.last.map { $0.result == nil && !$0.isEnded } ?? false }

  public init() {}

  public func toolCall(_ id: String) -> ToolCall? { toolCallIndex[id].map { toolCalls[$0] } }

  public func task(_ id: String) -> ClaudeTask? { tasks.first { $0.id == id } }

  /// The main thread as Markdown: prompts, replies, and one line per tool call.
  /// Prompts appear only when the session ran with `replayUserMessages`.
  public func markdown() -> String {
    var sections: [String] = []

    for message in messages {
      switch message.kind {
      case .user(let user) where message.raw["isReplay"]?.bool == true:
        sections.append("## User\n\n" + user.content.text)
      case .assistant(let assistant):
        for block in assistant.message.content {
          switch block {
          case .text(let text): sections.append("## Claude\n\n" + text)
          case .toolUse(_, let name, let input): sections.append("> \(name): \(input["description"]?.string ?? input["command"]?.string ?? input["file_path"]?.string ?? "")")
          default: break
          }
        }
      default:
        break
      }
    }

    return sections.joined(separator: "\n\n") + "\n"
  }

  /// Closes the open turn without a result, as a process that exits mid-turn leaves it. Its status becomes `ended`.
  public mutating func endTurn() {
    if turnIsOpen { turns[turns.count - 1].isEnded = true }
  }

  /// Marks the open turn as stopped by the host, so the error result the CLI sends for an interrupt does not fail it.
  public mutating func interruptTurn() {
    if turnIsOpen { turns[turns.count - 1].isInterrupted = true }
  }

  /// Marks every task still active as stopped. Nothing runs once the process has exited, and no frame will say so.
  public mutating func stopActiveTasks() {
    for index in tasks.indices where tasks[index].status.isActive {
      tasks[index].status = .stopped
      tasks[index].settleEnd(at: tasks[index].messages.last?.timestamp ?? latestDate)
    }
  }

  public mutating func apply(_ message: Message) {
    if case .streamEvent = message.kind { return }

    let parent = message.raw["parent_tool_use_id"]?.string
    latestDate = message.timestamp ?? latestDate

    // A saved prompt records the mode it was sent in; a live session reports it at launch and after every change.
    switch message.kind {
    case .systemInit(let info): permissionMode = info.permissionMode
    case .status(let status): permissionMode = status.permissionMode ?? permissionMode
    case .user where parent == nil: permissionMode = message.raw["permissionMode"]?.string.map(PermissionMode.init(rawValue:)) ?? permissionMode
    default: break
    }

    if let parent, let index = tasks.firstIndex(where: { $0.id == parent }) {
      tasks[index].messages.append(message)
    } else {
      switch message.kind {
      case .systemInit, .assistant, .user:
        if !turnIsOpen { turns.append(Turn(id: turns.count, permissionMode: permissionMode, messageRange: messages.count..<messages.count)) }
      default:
        break
      }

      messages.append(message)

      if turnIsOpen {
        turns[turns.count - 1].messageRange = turns[turns.count - 1].messageRange.lowerBound..<messages.count
        turns[turns.count - 1].startedAt = turns[turns.count - 1].startedAt ?? message.timestamp
        turns[turns.count - 1].lastFrameAt = message.timestamp ?? turns[turns.count - 1].lastFrameAt
      }
    }

    // A frame without a uuid is named by its place in `messages`, which only ever grows.
    let itemPrefix = message.uuid ?? "message-\(messages.count - 1)"

    switch message.kind {
    case .assistant(let assistant):
      if parent == nil, turnIsOpen {
        for (index, block) in assistant.message.content.enumerated() {
          let blockId = "\(itemPrefix)#\(index)"

          switch block {
          case .text(let text): turns[turns.count - 1].items.append(TurnItem(id: blockId, content: .text(text)))
          case .thinking(let text, _): turns[turns.count - 1].items.append(TurnItem(id: blockId, content: .thinking(text)))
          case .redactedThinking: turns[turns.count - 1].items.append(TurnItem(id: blockId, content: .thinking("")))
          case .toolUse(let id, _, _): turns[turns.count - 1].items.append(TurnItem(id: id, content: .toolCall(id)))
          default: break
          }
        }
      }

      for case .toolUse(let id, let name, let input) in assistant.message.content {
        toolCallIndex[id] = toolCalls.count
        toolCalls.append(ToolCall(id: id, name: name, input: input, parentToolUseId: parent, startedAt: message.timestamp))

        if parent == nil, turnIsOpen { turns[turns.count - 1].toolCallIds.append(id) }

        guard name == "Agent" || name == "Task" else { continue }
        tasks.append(ClaudeTask(id: id, toolUseId: id, parentId: parent, kind: .agent, description: input["description"]?.string ?? "", prompt: input["prompt"]?.string, subagentType: input["subagent_type"]?.string, startedAt: message.timestamp))
      }
    case .user(let user):
      if parent == nil, message.raw["isReplay"]?.bool == true, turnIsOpen {
        let handback = Handback(origin: message.raw["origin"])

        if turns[turns.count - 1].prompt == nil, turns[turns.count - 1].items.isEmpty {
          turns[turns.count - 1].prompt = user.content
          turns[turns.count - 1].origin = message.raw["turnOrigin"]?.string
          turns[turns.count - 1].handback = handback
        } else if !user.content.text.isEmpty || user.content.contains(where: { if case .image = $0 { true } else { false } }) {
          turns[turns.count - 1].items.append(TurnItem(id: "\(itemPrefix)#0", content: .prompt(user.content, origin: message.raw["turnOrigin"]?.string, handback: handback)))
        }
      }

      // Stopping a turn at a permission prompt records the call as a refusal, then adds the interruption line right after it.
      if parent == nil, EnglishMarkers.isInterruption(user.content.text), messages.count > 1, case .user(let previous) = messages[messages.count - 2].kind {
        for case .toolResult(let toolUseId, _, true) in previous.content {
          guard let index = toolCallIndex[toolUseId], toolCalls[index].nonExecution == "user-rejected" else { continue }

          toolCalls[index].nonExecution = "interrupted"
        }
      }

      for case .toolResult(let toolUseId, let content, let isError) in user.content {
        if let index = toolCallIndex[toolUseId] {
          toolCalls[index].result = content
          toolCalls[index].isError = isError
          toolCalls[index].output = user.toolUseResult
          toolCalls[index].lineDelta = isError ? nil : LineDelta(output: user.toolUseResult)
          toolCalls[index].endedAt = message.timestamp
          toolCalls[index].nonExecution = user.nonExecution[toolUseId]
          toolCalls[index].meta = user.toolMeta
        }

        // SendMessage to a stopped agent, as after a restart, runs it again under its old Agent call.
        if !isError, let resumed = user.toolUseResult?["resumedAgentId"]?.string, let index = tasks.firstIndex(where: { $0.taskId == resumed }) {
          tasks[index].status = .running
          tasks[index].endedAt = nil
          continue
        }

        guard let index = tasks.firstIndex(where: { $0.id == toolUseId }) else { continue }
        let result = user.toolUseResult
        tasks[index].taskId = result?["agentId"]?.string ?? tasks[index].taskId

        if isError {
          tasks[index].status = .failed
          tasks[index].summary = content.text.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if result?["status"]?.string == "async_launched" {
          tasks[index].isBackground = true
        } else {
          tasks[index].status = .completed
          // The result's own content holds the report without the hand-back framing; a host harness adds a block of tool names.
          let blocks = (result?["content"]?.array ?? []).compactMap { $0["text"]?.string }.filter { !$0.hasPrefix("<tools-used-before-summary>") }
          tasks[index].summary = blocks.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }

        tasks[index].settleEnd(at: latestDate)
      }
    case .result(let result):
      if parent == nil, turnIsOpen { turns[turns.count - 1].result = result }
    case .system(let subtype):
      if subtype == "compact_boundary", parent == nil, turnIsOpen {
        let trigger = (message.raw["compact_metadata"] ?? message.raw["compactMetadata"])?["trigger"]?.string
        turns[turns.count - 1].items.append(TurnItem(id: "\(itemPrefix)#0", content: .compaction(trigger: trigger)))
      }

      if subtype == "turn_duration", parent == nil, !turns.isEmpty, let milliseconds = message.raw["durationMs"]?.int { turns[turns.count - 1].loggedDuration = .milliseconds(milliseconds) }

      // A notice between turns, such as one the CLI writes as it exits, stays with the turn before it.
      if Self.noticeTypes.contains(subtype), parent == nil, !turns.isEmpty { turns[turns.count - 1].items.append(TurnItem(id: "\(itemPrefix)#0", content: .notice(subtype, line: message.raw))) }

      applyTaskFrame(subtype, message.raw)
    case .unknown(let type):
      if Self.noticeTypes.contains(type), parent == nil, !turns.isEmpty { turns[turns.count - 1].items.append(TurnItem(id: "\(itemPrefix)#0", content: .notice(type, line: message.raw))) }
    default:
      break
    }
  }
}
