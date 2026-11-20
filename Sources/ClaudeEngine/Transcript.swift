import Foundation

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

  public var status: Status { result == nil ? .running : isError ? .failed : .completed }
}

/// The main-thread frames from a turn's start through its result.
/// A turn opens on the first init, assistant or user frame after the previous result.
public struct Turn: Sendable, Identifiable {
  public enum Status: String, Sendable {
    /// `ended` is a turn closed without a result frame, as every turn loaded from history is.
    case running, completed, failed, ended
  }

  public let id: Int
  /// The prompt that opened the turn. Live sessions have it only with `replayUserMessages`,
  /// and not for turns a finished background task started.
  public internal(set) var prompt: [ContentBlock]?
  /// Where the prompt came from when the CLI records it: `human`, `task_notification`, `scheduled`, `peer` and others.
  public internal(set) var origin: String?
  /// Indices into `Transcript.messages`.
  public internal(set) var messageRange: Range<Int>
  /// Main-thread tool calls in order, as ids into `Transcript.toolCalls`.
  public internal(set) var toolCallIds: [String] = []
  public internal(set) var result: ResultMessage?
  var isEnded = false

  public var status: Status { result.map { $0.isError ? .failed : .completed } ?? (isEnded ? .ended : .running) }
}

/// Splits the message stream into the main thread and one thread per subagent,
/// groups the main thread into turns, pairs every tool call with its result and tracks tasks.
/// Stream events are skipped; feed them to a renderer directly.
public struct Transcript: Sendable {
  public private(set) var messages: [Message] = []
  public private(set) var turns: [Turn] = []
  /// Every tool call in the session, subagents' included.
  public private(set) var toolCalls: [ToolCall] = []
  /// Agents, background Bash commands, monitors and workflows.
  public internal(set) var tasks: [ClaudeTask] = []
  private var toolCallIndex: [String: Int] = [:]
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

  /// Closes the open turn without a result.
  mutating func endTurn() {
    if turnIsOpen { turns[turns.count - 1].isEnded = true }
  }

  public mutating func apply(_ message: Message) {
    if case .streamEvent = message.kind { return }

    let parent = message.raw["parent_tool_use_id"]?.string

    if let parent, let index = tasks.firstIndex(where: { $0.id == parent }) {
      tasks[index].messages.append(message)
    } else {
      switch message.kind {
      case .systemInit, .assistant, .user:
        if !turnIsOpen { turns.append(Turn(id: turns.count, messageRange: messages.count..<messages.count)) }
      default:
        break
      }

      messages.append(message)

      if turnIsOpen { turns[turns.count - 1].messageRange = turns[turns.count - 1].messageRange.lowerBound..<messages.count }
    }

    switch message.kind {
    case .assistant(let assistant):
      for case .toolUse(let id, let name, let input) in assistant.message.content {
        toolCallIndex[id] = toolCalls.count
        toolCalls.append(ToolCall(id: id, name: name, input: input, parentToolUseId: parent))

        if parent == nil, turnIsOpen { turns[turns.count - 1].toolCallIds.append(id) }

        guard name == "Agent" || name == "Task" else { continue }
        tasks.append(ClaudeTask(id: id, toolUseId: id, parentId: parent, kind: .agent, description: input["description"]?.string ?? "", prompt: input["prompt"]?.string, subagentType: input["subagent_type"]?.string))
      }
    case .user(let user):
      if parent == nil, message.raw["isReplay"]?.bool == true, turnIsOpen, turns[turns.count - 1].prompt == nil {
        turns[turns.count - 1].prompt = user.content
        turns[turns.count - 1].origin = message.raw["turnOrigin"]?.string
      }

      for case .toolResult(let toolUseId, let content, let isError) in user.content {
        if let index = toolCallIndex[toolUseId] {
          toolCalls[index].result = content
          toolCalls[index].isError = isError
          toolCalls[index].output = user.toolUseResult
        }

        guard let index = tasks.firstIndex(where: { $0.id == toolUseId }) else { continue }
        let result = user.toolUseResult
        tasks[index].taskId = result?["agentId"]?.string ?? tasks[index].taskId

        if isError {
          tasks[index].status = .failed
          tasks[index].summary = content.text
        } else if result?["status"]?.string == "async_launched" {
          tasks[index].isBackground = true
        } else {
          tasks[index].status = .completed
          tasks[index].summary = content.text
        }
      }
    case .result(let result):
      if parent == nil, turnIsOpen { turns[turns.count - 1].result = result }
    case .system(let subtype):
      applyTaskFrame(subtype, message.raw)
    default:
      break
    }
  }
}
