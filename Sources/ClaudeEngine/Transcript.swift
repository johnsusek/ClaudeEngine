import Foundation

/// One Agent tool call and the messages its subagent produced.
public struct AgentRun: Sendable, Identifiable {
  public enum Status: String, Sendable {
    case running, completed, failed, stopped
  }

  /// The Agent tool_use id. Subagent messages carry it as `parent_tool_use_id`.
  public let id: String
  /// The tool_use id of the agent that launched this one, for nested agents.
  public let parentToolUseId: String?
  public let subagentType: String?
  public let description: String
  public let prompt: String
  public internal(set) var agentId: String?
  public internal(set) var isBackground = false
  public internal(set) var status = Status.running
  /// The agent's final report, or the error when it failed.
  public internal(set) var summary: String?
  public internal(set) var messages: [Message] = []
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

  public var status: Status { result == nil ? .running : isError ? .failed : .completed }
}

/// The main-thread frames from a turn's start through its result.
/// A turn opens on the first init, assistant or user frame after the previous result.
public struct Turn: Sendable, Identifiable {
  public enum Status: String, Sendable {
    case running, completed, failed
  }

  public let id: Int
  /// The replayed prompt. Nil without `replayUserMessages`, and for turns a finished background task started.
  public internal(set) var prompt: [ContentBlock]?
  /// Indices into `Transcript.messages`.
  public internal(set) var messageRange: Range<Int>
  /// Main-thread tool calls in order, as ids into `Transcript.toolCalls`.
  public internal(set) var toolCallIds: [String] = []
  public internal(set) var result: ResultMessage?

  public var status: Status { result.map { $0.isError ? .failed : .completed } ?? .running }
}

/// Splits the message stream into the main thread and one thread per subagent,
/// groups the main thread into turns and pairs every tool call with its result.
/// Stream events are skipped; feed them to a renderer directly.
public struct Transcript: Sendable {
  public private(set) var messages: [Message] = []
  public private(set) var turns: [Turn] = []
  /// Every tool call in the session, subagents' included.
  public private(set) var toolCalls: [ToolCall] = []
  public private(set) var agents: [AgentRun] = []
  private var toolCallIndex: [String: Int] = [:]
  private var agentIndex: [String: Int] = [:]
  private var turnIsOpen: Bool { turns.last.map { $0.result == nil } ?? false }

  public init() {}

  public func toolCall(_ id: String) -> ToolCall? { toolCallIndex[id].map { toolCalls[$0] } }

  public func agent(_ toolUseId: String) -> AgentRun? { agentIndex[toolUseId].map { agents[$0] } }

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

  public mutating func apply(_ message: Message) {
    if case .streamEvent = message.kind { return }

    let parent = message.raw["parent_tool_use_id"]?.string

    if let parent, let index = agentIndex[parent] {
      agents[index].messages.append(message)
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
        agentIndex[id] = agents.count
        agents.append(AgentRun(id: id, parentToolUseId: parent, subagentType: input["subagent_type"]?.string, description: input["description"]?.string ?? "", prompt: input["prompt"]?.string ?? ""))
      }
    case .user(let user):
      if parent == nil, message.raw["isReplay"]?.bool == true, turnIsOpen, turns[turns.count - 1].prompt == nil { turns[turns.count - 1].prompt = user.content }

      for case .toolResult(let toolUseId, let content, let isError) in user.content {
        if let index = toolCallIndex[toolUseId] {
          toolCalls[index].result = content
          toolCalls[index].isError = isError
          toolCalls[index].output = user.toolUseResult
        }

        guard let index = agentIndex[toolUseId] else { continue }
        let result = user.toolUseResult
        agents[index].agentId = result?["agentId"]?.string ?? agents[index].agentId

        if isError {
          agents[index].status = .failed
          agents[index].summary = content.text
        } else if result?["status"]?.string == "async_launched" {
          agents[index].isBackground = true
        } else {
          agents[index].status = .completed
          agents[index].summary = content.text
        }
      }
    case .result(let result):
      if parent == nil, turnIsOpen { turns[turns.count - 1].result = result }
    case .system("task_started"):
      guard let index = message.raw["tool_use_id"]?.string.flatMap({ agentIndex[$0] }) else { return }
      agents[index].agentId = message.raw["task_id"]?.string ?? agents[index].agentId
      agents[index].isBackground = message.raw["is_backgrounded"]?.bool ?? agents[index].isBackground
    case .system("task_notification"):
      guard let index = message.raw["tool_use_id"]?.string.flatMap({ agentIndex[$0] }) else { return }
      agents[index].status = message.raw["status"]?.string.flatMap(AgentRun.Status.init) ?? agents[index].status
      agents[index].summary = message.raw["summary"]?.string ?? agents[index].summary
    default:
      break
    }
  }
}
