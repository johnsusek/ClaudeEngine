import Foundation

/// A partial-message event, sent when ``SessionOptions/includePartialMessages`` is on.
///
/// The events follow the Messages API's streaming format. The complete ``AssistantMessage`` arrives after them.
public struct StreamEvent: Sendable, Decodable {
  /// New content for the block at an index.
  public enum Delta: Sendable, Hashable {
    case text(String)
    case thinking(String)
    case signature(String)
    /// A fragment of a tool call's input JSON; the fragments join into the whole input.
    case inputJSON(String)
    case unknown(JSONValue)
  }

  /// One server-sent event of the Messages API.
  public enum Event: Sendable {
    case messageStart(id: String?, model: String?)
    case contentBlockStart(index: Int, block: ContentBlock)
    case contentBlockDelta(index: Int, delta: Delta)
    case contentBlockStop(index: Int)
    case messageDelta(stopReason: String?, usage: Usage?)
    case messageStop
    case unknown(JSONValue)
  }

  public let event: Event
  /// The Agent tool call whose subagent is writing; nil for the main conversation.
  public let parentToolUseId: String?

  private enum CodingKeys: String, CodingKey {
    case event
    case parentToolUseId = "parent_tool_use_id"
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    parentToolUseId = try container.decodeIfPresent(String.self, forKey: .parentToolUseId)
    event = try container.decode(Event.self, forKey: .event)
  }
}

extension StreamEvent.Event: Decodable {
  private enum CodingKeys: String, CodingKey {
    case type, index, message, delta, usage
    case contentBlock = "content_block"
  }

  private enum MessageKeys: String, CodingKey {
    case id, model
    case stopReason = "stop_reason"
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)

    switch try container.decode(String.self, forKey: .type) {
    case "message_start":
      let message = try container.nestedContainer(keyedBy: MessageKeys.self, forKey: .message)
      self = .messageStart(id: try message.decodeIfPresent(String.self, forKey: .id), model: try message.decodeIfPresent(String.self, forKey: .model))
    case "content_block_start":
      self = .contentBlockStart(index: try container.decode(Int.self, forKey: .index), block: try container.decode(ContentBlock.self, forKey: .contentBlock))
    case "content_block_delta":
      self = .contentBlockDelta(index: try container.decode(Int.self, forKey: .index), delta: try container.decode(StreamEvent.Delta.self, forKey: .delta))
    case "content_block_stop":
      self = .contentBlockStop(index: try container.decode(Int.self, forKey: .index))
    case "message_delta":
      let delta = try container.nestedContainer(keyedBy: MessageKeys.self, forKey: .delta)
      self = .messageDelta(stopReason: try delta.decodeIfPresent(String.self, forKey: .stopReason), usage: try container.decodeIfPresent(Usage.self, forKey: .usage))
    case "message_stop":
      self = .messageStop
    default:
      self = .unknown(try JSONValue(from: decoder))
    }
  }
}

extension StreamEvent.Delta: Decodable {
  private enum CodingKeys: String, CodingKey {
    case type, text, thinking, signature
    case partialJSON = "partial_json"
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)

    switch try container.decode(String.self, forKey: .type) {
    case "text_delta": self = .text(try container.decode(String.self, forKey: .text))
    case "thinking_delta": self = .thinking(try container.decode(String.self, forKey: .thinking))
    case "signature_delta": self = .signature(try container.decode(String.self, forKey: .signature))
    case "input_json_delta": self = .inputJSON(try container.decode(String.self, forKey: .partialJSON))
    default: self = .unknown(try JSONValue(from: decoder))
    }
  }
}
