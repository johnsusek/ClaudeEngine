import Foundation

/// One stream-json message from the CLI that is not part of the control protocol. It decodes the lines of the CLI's saved
/// transcripts too.
///
/// Only `system` frames and frame types this library does not know keep their whole frame, in ``fields``; every other frame keeps
/// just its typed fields, so a long transcript holds no second copy of itself.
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
    /// Any other `system` frame. Read its fields from ``Message/fields``.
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
  /// The message's id in the transcript, for ``SessionOptions/resumeSessionAt`` and ``ClaudeSession/rewindFiles(to:dryRun:)``.
  public let uuid: String?
  /// When the CLI wrote the frame. Only `assistant` and `user` frames carry a date, live and in saved transcripts.
  public let timestamp: Date?
  /// The Agent tool call whose subagent wrote this frame; nil for the main conversation.
  public var parentToolUseId: String?
  /// A prompt the CLI echoes back, as opposed to a tool result or a reply.
  public var isReplay: Bool
  /// Where a replayed prompt came from, such as `human`, `peer` or `task_notification`.
  public var turnOrigin: String?
  /// The CLI's record of who sent a prompt, such as a subagent handing back its report.
  public var origin: JSONValue?
  /// The API error an assistant frame stands in for, such as `rate_limit`.
  public let error: String?
  /// The model the user picked, which a fallback can make differ from the one that replied. Only saved transcripts carry it.
  public let requestedModel: String?
  /// The effort level a reply ran at. Only saved transcripts carry it.
  public let effort: String?
  /// The permission mode a saved prompt was sent in, or a `system/status` frame reports.
  public let permissionMode: PermissionMode?
  /// The whole frame of a ``Kind/system(subtype:)`` or ``Kind/unknown(type:)`` message, whose fields vary by subtype. Nil for every
  /// other kind.
  public let fields: JSONValue?

  public init(kind: Kind, uuid: String? = nil, timestamp: Date? = nil, parentToolUseId: String? = nil, isReplay: Bool = false, turnOrigin: String? = nil, origin: JSONValue? = nil, error: String? = nil, requestedModel: String? = nil, effort: String? = nil, permissionMode: PermissionMode? = nil, fields: JSONValue? = nil) {
    self.kind = kind
    self.uuid = uuid
    self.timestamp = timestamp
    self.parentToolUseId = parentToolUseId
    self.isReplay = isReplay
    self.turnOrigin = turnOrigin
    self.origin = origin
    self.error = error
    self.requestedModel = requestedModel
    self.effort = effort
    self.permissionMode = permissionMode
    self.fields = fields
  }

  /// The frame's `type` field.
  public var type: String {
    switch kind {
    case .systemInit, .taskSummary, .status, .titleChanged, .system: "system"
    case .assistant: "assistant"
    case .user: "user"
    case .result: "result"
    case .promptSuggestion: "prompt_suggestion"
    case .streamEvent: "stream_event"
    case .unknown(let type): type
    }
  }

  /// Reads the CLI's ISO 8601 dates, with or without fractional seconds.
  public static func date(_ text: String) -> Date? {
    for style in [Date.ISO8601FormatStyle(includingFractionalSeconds: true), Date.ISO8601FormatStyle()] {
      do {
        return try style.parse(text)
      } catch {
        continue
      }
    }

    return nil
  }
}

extension Message: Decodable {
  private enum CodingKeys: String, CodingKey {
    case type, subtype, uuid, timestamp, isReplay, turnOrigin, origin, error, requestedModel, effort, permissionMode, detail, title, suggestion
    case parentToolUseId = "parent_tool_use_id"
  }

  /// Decodes a frame or a transcript line. A frame type this library does not know becomes ``Kind/unknown(type:)``.
  ///
  /// - Throws: A `DecodingError` when a known type is missing fields it needs.
  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let type = try container.decodeIfPresent(String.self, forKey: .type) ?? ""
    let subtype = try container.decodeIfPresent(String.self, forKey: .subtype)
    var fields: JSONValue?

    switch type {
    case "system" where subtype == "init":
      kind = .systemInit(try SystemInit(from: decoder))
    case "system" where subtype == "task_summary":
      kind = .taskSummary(try container.decodeIfPresent(String.self, forKey: .detail))
    case "system" where subtype == "status":
      kind = .status(try SystemStatus(from: decoder))
    case "system" where subtype == "session_title_changed":
      kind = .titleChanged(try container.decodeIfPresent(String.self, forKey: .title) ?? "")
    case "system":
      kind = .system(subtype: subtype ?? "")
      fields = try JSONValue(from: decoder)
    case "assistant":
      kind = .assistant(try AssistantMessage(from: decoder))
    case "user":
      kind = .user(try UserMessage(from: decoder))
    case "result":
      kind = .result(try ResultMessage(from: decoder))
    case "prompt_suggestion":
      kind = .promptSuggestion(try container.decodeIfPresent(String.self, forKey: .suggestion) ?? "")
    case "stream_event":
      kind = .streamEvent(try StreamEvent(from: decoder))
    default:
      kind = .unknown(type: type)
      fields = try JSONValue(from: decoder)
    }

    self.fields = fields
    uuid = try container.decodeIfPresent(String.self, forKey: .uuid)
    timestamp = try container.decodeIfPresent(String.self, forKey: .timestamp).flatMap(Self.date)
    parentToolUseId = try container.decodeIfPresent(String.self, forKey: .parentToolUseId)
    isReplay = try container.decodeIfPresent(Bool.self, forKey: .isReplay) ?? false
    turnOrigin = try container.decodeIfPresent(String.self, forKey: .turnOrigin)
    origin = try container.decodeIfPresent(JSONValue.self, forKey: .origin)
    // Synthetic replies name their error with a string; anything else present still marks the frame as an error.
    let error = try container.decodeIfPresent(JSONValue.self, forKey: .error)
    self.error = error.flatMap { $0 == .null ? nil : $0.string ?? "unknown" }
    requestedModel = try container.decodeIfPresent(String.self, forKey: .requestedModel)
    effort = try container.decodeIfPresent(String.self, forKey: .effort)
    permissionMode = try container.decodeIfPresent(PermissionMode.self, forKey: .permissionMode)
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
  /// `standard`, or `fast` for a request fast mode served.
  public let speed: String?

  private enum CodingKeys: String, CodingKey {
    case speed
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
}

/// A user turn: tool results the CLI produced, or a replayed prompt.
public struct UserMessage: Sendable, Decodable {
  public let content: [ContentBlock]
  /// The tool's structured result, which the CLI keeps beside the text the model sees. Base64 image and document bytes are left
  /// out, since ``content`` already holds them decoded.
  public let toolUseResult: JSONValue?
  /// Why calls this message answers did not run to their end, by tool_use id, such as `denied` or `interrupted`.
  public let nonExecution: [String: String]
  /// The `_meta` an MCP tool returned with its result.
  public let toolMeta: JSONValue?

  private enum CodingKeys: String, CodingKey {
    case message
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

  public init(content: [ContentBlock], toolUseResult: JSONValue? = nil, nonExecution: [String: String] = [:], toolMeta: JSONValue? = nil) {
    self.content = content
    self.toolUseResult = toolUseResult
    self.nonExecution = nonExecution
    self.toolMeta = toolMeta
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let body = try container.nestedContainer(keyedBy: BodyKeys.self, forKey: .message)
    let liveResult = try container.decodeIfPresent(JSONValue.self, forKey: .toolUseResult)
    toolUseResult = try (liveResult ?? container.decodeIfPresent(JSONValue.self, forKey: .savedToolUseResult))?.withoutMediaBytes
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

private extension JSONValue {
  /// The value without base64 media: a content block's `source.data` and the `base64` of a file Read returned as an image.
  var withoutMediaBytes: JSONValue {
    switch self {
    case .array(let values):
      return .array(values.map(\.withoutMediaBytes))
    case .object(var fields):
      fields["base64"] = nil
      if fields["type"]?.string == "base64" { fields["data"] = nil }
      return .object(fields.mapValues(\.withoutMediaBytes))
    default:
      return self
    }
  }
}
