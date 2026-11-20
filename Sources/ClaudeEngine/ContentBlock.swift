import Foundation

/// A content block inside an assistant or user message.
public enum ContentBlock: Sendable, Hashable {
  case text(String)
  case thinking(String, signature: String?)
  case redactedThinking(String)
  case toolUse(id: String, name: String, input: JSONValue)
  case toolResult(toolUseId: String, content: JSONValue, isError: Bool)
  case image(source: JSONValue)
  case unknown(JSONValue)
}

extension ContentBlock: Decodable {
  private enum CodingKeys: String, CodingKey {
    case type, text, thinking, signature, data, id, name, input, content, source
    case toolUseId = "tool_use_id"
    case isError = "is_error"
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)

    switch try container.decode(String.self, forKey: .type) {
    case "text":
      self = .text(try container.decode(String.self, forKey: .text))
    case "thinking":
      self = .thinking(try container.decode(String.self, forKey: .thinking), signature: try container.decodeIfPresent(String.self, forKey: .signature))
    case "redacted_thinking":
      self = .redactedThinking(try container.decode(String.self, forKey: .data))
    case "tool_use":
      self = .toolUse(id: try container.decode(String.self, forKey: .id), name: try container.decode(String.self, forKey: .name), input: try container.decodeIfPresent(JSONValue.self, forKey: .input) ?? [:])
    case "tool_result":
      self = .toolResult(toolUseId: try container.decode(String.self, forKey: .toolUseId), content: try container.decodeIfPresent(JSONValue.self, forKey: .content) ?? .null, isError: try container.decodeIfPresent(Bool.self, forKey: .isError) ?? false)
    case "image":
      self = .image(source: try container.decode(JSONValue.self, forKey: .source))
    default:
      self = .unknown(try JSONValue(from: decoder))
    }
  }
}

/// Content a host sends as part of a user message.
public enum InputBlock: Sendable, Hashable {
  case text(String)
  case image(Data, mediaType: String)

  var json: JSONValue {
    switch self {
    case .text(let text):
      ["type": "text", "text": .string(text)]
    case .image(let data, let mediaType):
      ["type": "image", "source": ["type": "base64", "media_type": .string(mediaType), "data": .string(data.base64EncodedString())]]
    }
  }
}
