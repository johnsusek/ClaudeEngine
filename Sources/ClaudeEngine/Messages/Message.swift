import Foundation

/// One stream-json message from the CLI that is not part of the control protocol.
///
/// ``raw`` always holds the full frame, so fields the typed models skip stay reachable.
/// ``decode(_:from:)`` also reads the lines of the CLI's saved transcripts.
public struct Message: Sendable {
  /// The frame's type, decoded.
  public enum Kind: Sendable {
    /// `system/init`.
    case systemInit(SystemInit)
    /// `system/task_summary`: the CLI's one line on what it is doing now, nil when it goes idle.
    /// The CLI sends these only to hosts it writes summaries for, which it decides from `CLAUDE_CODE_ENTRYPOINT`.
    case taskSummary(String?)
    /// `system/status`: what the CLI is doing between frames, and the permission mode whenever it changes.
    case status(SystemStatus)
    /// `system/session_title_changed`: the session's name, after each rename and at launch when it has one. AI titles do not count.
    case titleChanged(String)
    /// `prompt_suggestion`: the predicted next prompt, after each turn when ``SessionOptions/promptSuggestions`` is on.
    case promptSuggestion(String)
    /// Any other `system` frame. Read its fields from ``Message/raw``.
    case system(subtype: String)
    case assistant(AssistantMessage)
    case user(UserMessage)
    /// The end of a turn.
    case result(ResultMessage)
    /// Partial output, with ``SessionOptions/includePartialMessages`` on.
    case streamEvent(StreamEvent)
    /// A frame type this library does not know, such as one a newer CLI added.
    case unknown(type: String)
  }

  public let kind: Kind
  /// The whole frame.
  public let raw: JSONValue
  /// When the CLI wrote the frame. Only `assistant` and `user` frames carry a date, live and in saved transcripts.
  public let timestamp: Date?

  /// The frame's `type` field.
  public var type: String { raw["type"]?.string ?? "" }
  public var sessionId: String? { raw["session_id"]?.string }
  /// The message's id in the transcript, for ``SessionOptions/resumeSessionAt`` and ``ClaudeSession/rewindFiles(to:dryRun:)``.
  public var uuid: String? { raw["uuid"]?.string }

  /// Wraps a decoded frame, reading ``timestamp`` from it.
  public init(kind: Kind, raw: JSONValue) {
    self.kind = kind
    self.raw = raw
    timestamp = raw["timestamp"]?.string.flatMap { text in
      (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)) ?? (try? Date.ISO8601FormatStyle().parse(text))
    }
  }

  /// Decodes a frame or a transcript line.
  ///
  /// - Parameters:
  ///   - raw: The frame parsed as JSON.
  ///   - data: The same frame's bytes, decoded again into the typed models.
  /// - Returns: The message. A frame type this library does not know becomes ``Kind/unknown(type:)``.
  /// - Throws: A `DecodingError` when a known type is missing fields it needs.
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
  /// An MCP server and its connection status at launch.
  public struct McpServer: Sendable, Decodable, Hashable {
    public let name: String
    public let status: String
  }

  public let sessionId: String
  public let cwd: String
  public let model: String
  public let permissionMode: PermissionMode
  /// Every tool the model can call.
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

/// `system/status`. The CLI sends one with ``permissionMode`` after every mode change, whether a
/// `set_permission_mode` request, an approved plan or an allowed "accept edits for this session" made it.
public struct SystemStatus: Sendable, Decodable, Hashable {
  /// `requesting` or `compacting`; nil on a frame that only reports the mode.
  public let status: String?
  public let permissionMode: PermissionMode?
}

/// Token counts for one request or a whole turn.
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
  /// The API message.
  public struct Body: Sendable, Decodable {
    public let id: String
    public let model: String
    public let content: [ContentBlock]
    /// Such as `end_turn` or `tool_use`.
    public let stopReason: String?
    public let usage: Usage?

    private enum CodingKeys: String, CodingKey {
      case id, model, content, usage
      case stopReason = "stop_reason"
    }
  }

  public let message: Body
  /// The Agent tool call whose subagent wrote this message; nil for the main conversation.
  public let parentToolUseId: String?

  private enum CodingKeys: String, CodingKey {
    case message
    case parentToolUseId = "parent_tool_use_id"
  }
}

/// A user turn: tool results the CLI produced, or a replayed prompt.
public struct UserMessage: Sendable, Decodable {
  public let content: [ContentBlock]
  /// The Agent tool call whose subagent this message belongs to; nil for the main conversation.
  public let parentToolUseId: String?
  /// The tool's structured result, which the CLI keeps beside the text the model sees.
  public let toolUseResult: JSONValue?
  /// Why calls this message answers did not run to their end, by tool_use id, such as `denied` or `interrupted`.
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
  /// `success`, or the kind of error, such as `error_max_turns`.
  public let subtype: String
  public let isError: Bool
  /// The final assistant text.
  public let result: String?
  public let errors: [String]?
  public let stopReason: String?
  /// API requests the turn made.
  public let numTurns: Int
  /// Wall time for the turn.
  public let durationMs: Int
  /// Time spent waiting on the API.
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
