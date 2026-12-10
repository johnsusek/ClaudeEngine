import Foundation

/// One stream-json message from the CLI that is not part of the control protocol.
/// `raw` always holds the full frame, so fields the typed models skip stay reachable.
public struct Message: Sendable {
  public enum Kind: Sendable {
    case systemInit(SystemInit)
    /// `system/task_summary`: the CLI's one line on what it is doing now, nil when it goes idle.
    /// The CLI sends these only to hosts it writes summaries for, which it decides from `CLAUDE_CODE_ENTRYPOINT`.
    case taskSummary(String?)
    /// `system/status`: what the CLI is doing between frames, and the permission mode whenever it changes.
    case status(SystemStatus)
    /// `system/session_title_changed`: the session's name, after each rename and at launch when it has one. AI titles do not count.
    case titleChanged(String)
    /// `prompt_suggestion`: the predicted next prompt, after each turn when `SessionOptions.promptSuggestions` is on.
    case promptSuggestion(String)
    case system(subtype: String)
    case assistant(AssistantMessage)
    case user(UserMessage)
    case result(ResultMessage)
    case streamEvent(StreamEvent)
    case unknown(type: String)
  }

  public let kind: Kind
  public let raw: JSONValue
  /// When the CLI wrote the frame. Only `assistant` and `user` frames carry a date, live and in saved transcripts.
  public let timestamp: Date?

  public var type: String { raw["type"]?.string ?? "" }
  public var sessionId: String? { raw["session_id"]?.string }
  public var uuid: String? { raw["uuid"]?.string }

  public init(kind: Kind, raw: JSONValue) {
    self.kind = kind
    self.raw = raw
    timestamp = raw["timestamp"]?.string.flatMap { text in
      (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)) ?? (try? Date.ISO8601FormatStyle().parse(text))
    }
  }

  /// Decodes a frame. Unknown types become `.unknown`; a known type that fails to decode throws.
  public static func decode(_ raw: JSONValue, from data: Data) throws -> Message {
    let decoder = JSONDecoder()
    let type = raw["type"]?.string ?? ""
    let kind: Kind

    switch type {
    case "system" where raw["subtype"]?.string == "init":
      kind = .systemInit(try decoder.decode(SystemInit.self, from: data))
    case "system" where raw["subtype"]?.string == "task_summary":
      kind = .taskSummary(raw["detail"]?.string)
    case "system" where raw["subtype"]?.string == "status":
      kind = .status(try decoder.decode(SystemStatus.self, from: data))
    case "system" where raw["subtype"]?.string == "session_title_changed":
      kind = .titleChanged(raw["title"]?.string ?? "")
    case "system":
      kind = .system(subtype: raw["subtype"]?.string ?? "")
    case "assistant":
      kind = .assistant(try decoder.decode(AssistantMessage.self, from: data))
    case "user":
      kind = .user(try decoder.decode(UserMessage.self, from: data))
    case "result":
      kind = .result(try decoder.decode(ResultMessage.self, from: data))
    case "prompt_suggestion":
      kind = .promptSuggestion(raw["suggestion"]?.string ?? "")
    case "stream_event":
      kind = .streamEvent(try decoder.decode(StreamEvent.self, from: data))
    default:
      kind = .unknown(type: type)
    }

    return Message(kind: kind, raw: raw)
  }
}

/// `system/init`, sent once per process when the first turn starts.
public struct SystemInit: Sendable, Decodable {
  public struct McpServer: Sendable, Decodable, Hashable {
    public let name: String
    public let status: String
  }

  public let sessionId: String
  public let cwd: String
  public let model: String
  public let permissionMode: PermissionMode
  public let tools: [String]
  public let mcpServers: [McpServer]
  public let slashCommands: [String]
  public let skills: [String]?
  public let agents: [String]?
  public let outputStyle: String
  public let apiKeySource: String
  public let claudeCodeVersion: String
  public let capabilities: [String]?

  private enum CodingKeys: String, CodingKey {
    case cwd, model, permissionMode, tools, skills, agents, apiKeySource, capabilities
    case sessionId = "session_id"
    case mcpServers = "mcp_servers"
    case slashCommands = "slash_commands"
    case outputStyle = "output_style"
    case claudeCodeVersion = "claude_code_version"
  }
}

/// `system/status`. The CLI sends one with `permissionMode` after every mode change, whether a
/// `set_permission_mode` request, an approved plan or an allowed "accept edits for this session" made it.
public struct SystemStatus: Sendable, Decodable, Hashable {
  /// `requesting` or `compacting`; nil on a frame that only reports the mode.
  public let status: String?
  public let permissionMode: PermissionMode?
}

public struct Usage: Sendable, Decodable, Hashable {
  public let inputTokens: Int?
  public let outputTokens: Int?
  public let cacheCreationInputTokens: Int?
  public let cacheReadInputTokens: Int?

  private enum CodingKeys: String, CodingKey {
    case inputTokens = "input_tokens"
    case outputTokens = "output_tokens"
    case cacheCreationInputTokens = "cache_creation_input_tokens"
    case cacheReadInputTokens = "cache_read_input_tokens"
  }
}

/// A complete assistant message. With partial messages on, its text already arrived as stream events.
public struct AssistantMessage: Sendable, Decodable {
  public struct Body: Sendable, Decodable {
    public let id: String
    public let model: String
    public let content: [ContentBlock]
    public let stopReason: String?
    public let usage: Usage?

    private enum CodingKeys: String, CodingKey {
      case id, model, content, usage
      case stopReason = "stop_reason"
    }
  }

  public let message: Body
  public let parentToolUseId: String?

  private enum CodingKeys: String, CodingKey {
    case message
    case parentToolUseId = "parent_tool_use_id"
  }
}

/// A user turn: tool results the CLI produced, or a replayed prompt.
public struct UserMessage: Sendable, Decodable {
  public let content: [ContentBlock]
  public let parentToolUseId: String?
  public let toolUseResult: JSONValue?
  /// Why calls this message answers did not run to their end, by tool_use id, as `ToolCall.nonExecution` reads.
  public let nonExecution: [String: String]
  /// The `_meta` an MCP tool returned with its result.
  public let toolMeta: JSONValue?

  private enum CodingKeys: String, CodingKey {
    case message
    case parentToolUseId = "parent_tool_use_id"
    case toolUseResult = "tool_use_result"
    case toolResultMeta = "tool_result_meta"
    /// The spellings in the CLI's transcript files. `toolDenialKind` names the line's one tool result.
    case savedToolUseResult = "toolUseResult"
    case toolDenialKind
    case mcpMeta
  }

  private enum BodyKeys: String, CodingKey {
    case content
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let body = try container.nestedContainer(keyedBy: BodyKeys.self, forKey: .message)
    parentToolUseId = try container.decodeIfPresent(String.self, forKey: .parentToolUseId)
    let liveResult = try container.decodeIfPresent(JSONValue.self, forKey: .toolUseResult)
    toolUseResult = try liveResult ?? container.decodeIfPresent(JSONValue.self, forKey: .savedToolUseResult)
    toolMeta = try liveResult?["_meta"] ?? container.decodeIfPresent(JSONValue.self, forKey: .mcpMeta)?["_meta"]

    if let text = try? body.decode(String.self, forKey: .content) {
      content = [.text(text)]
    } else {
      content = try body.decode([ContentBlock].self, forKey: .content)
    }

    let meta = try container.decodeIfPresent([JSONValue].self, forKey: .toolResultMeta) ?? []
    var kinds = Dictionary(meta.compactMap { entry in entry["id"]?.string.flatMap { id in entry["non_execution_kind"]?.string.map { (id, $0) } } }) { first, _ in first }
    let resultIds = content.compactMap { block -> String? in
      guard case .toolResult(let id, _, _) = block else { return nil }
      return id
    }

    if let kind = try container.decodeIfPresent(String.self, forKey: .toolDenialKind), resultIds.count == 1 { kinds[resultIds[0]] = kind }

    nonExecution = kinds
  }
}

/// End of a turn.
public struct ResultMessage: Sendable, Decodable {
  public let subtype: String
  public let isError: Bool
  public let result: String?
  public let errors: [String]?
  public let stopReason: String?
  public let numTurns: Int
  public let durationMs: Int
  public let durationApiMs: Int
  /// A client-side estimate; subscription users are not billed this amount.
  public let totalCostUsd: Double?
  public let usage: Usage?

  private enum CodingKeys: String, CodingKey {
    case subtype, result, errors, usage
    case isError = "is_error"
    case stopReason = "stop_reason"
    case numTurns = "num_turns"
    case durationMs = "duration_ms"
    case durationApiMs = "duration_api_ms"
    case totalCostUsd = "total_cost_usd"
  }
}
