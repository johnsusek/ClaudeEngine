import Foundation
import UniformTypeIdentifiers

/// A content block inside an assistant or user message.
public enum ContentBlock: Sendable, Hashable {
  case text(String)
  /// What the text holds depends on ``SessionOptions/thinkingDisplay``.
  case thinking(String, signature: String?)
  /// Thinking the API encrypted, kept so it can be sent back.
  case redactedThinking(String)
  case toolUse(id: String, name: String, input: JSONValue)
  /// The output of the ``toolUse(id:name:input:)`` block with id `toolUseId`.
  case toolResult(toolUseId: String, content: [ContentBlock], isError: Bool)
  case image(MediaSource)
  /// A PDF.
  case document(MediaSource)
  /// A block type this library does not know.
  case unknown(JSONValue)
}

/// Where an image or document's bytes are.
public enum MediaSource: Sendable, Hashable {
  case base64(Data, mediaType: String)
  case url(String)
  case unknown(JSONValue)
}

extension [ContentBlock] {
  /// The text blocks joined by newlines.
  public var text: String {
    compactMap { block in
      guard case .text(let text) = block else { return nil }
      return text
    }.joined(separator: "\n")
  }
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
      self = .toolUse(id: try container.decode(String.self, forKey: .id), name: try container.decode(String.self, forKey: .name), input: try container.decodeShownValue(forKey: .input) ?? [:])
    case "tool_result":
      try decoder.checkDepth()
      let content: [ContentBlock]

      do {
        content = try container.decodeIfPresent(String.self, forKey: .content).map { [.text($0)] } ?? []
      } catch DecodingError.typeMismatch {
        content = try container.decode([ContentBlock].self, forKey: .content)
      }

      self = .toolResult(toolUseId: try container.decode(String.self, forKey: .toolUseId), content: content, isError: try container.decodeIfPresent(Bool.self, forKey: .isError) ?? false)
    case "image":
      self = .image(try container.decode(MediaSource.self, forKey: .source))
    case "document":
      self = .document(try container.decode(MediaSource.self, forKey: .source))
    default:
      self = .unknown(try JSONValue(from: decoder))
    }
  }
}

extension MediaSource: Decodable {
  private enum CodingKeys: String, CodingKey {
    case type, data, url
    case mediaType = "media_type"
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)

    switch try container.decode(String.self, forKey: .type) {
    case "base64":
      guard let data = Data(base64Encoded: try container.decode(String.self, forKey: .data)) else { throw DecodingError.dataCorruptedError(forKey: .data, in: container, debugDescription: "Invalid base64") }
      self = .base64(data, mediaType: try container.decode(String.self, forKey: .mediaType))
    case "url":
      self = .url(try container.decode(String.self, forKey: .url))
    default:
      self = .unknown(try JSONValue(from: decoder))
    }
  }
}

/// Content a host sends as part of a user message.
public enum InputBlock: Sendable, Hashable {
  case text(String)
  /// JPEG, PNG, GIF or WebP.
  case image(Data, mediaType: String)
  /// A PDF.
  case document(Data, mediaType: String)

  /// Reads an image or PDF from disk.
  ///
  /// - Parameter url: A JPEG, PNG, GIF, WebP or PDF file.
  /// - Throws: ``EngineError/unsupportedAttachment(_:)`` for any other type, or the error reading the file.
  public static func file(_ url: URL) throws -> InputBlock {
    let type = UTType(filenameExtension: url.pathExtension)
    let supportedImages: [UTType] = [.jpeg, .png, .gif, .webP]
    guard let type, let mediaType = type.preferredMIMEType, type == .pdf || supportedImages.contains(type) else { throw EngineError.unsupportedAttachment(url.path) }
    let data = try Data(contentsOf: url)
    return type == .pdf ? .document(data, mediaType: mediaType) : .image(data, mediaType: mediaType)
  }

  /// The block as the Messages API spells it.
  public var json: JSONValue {
    switch self {
    case .text(let text):
      ["type": "text", "text": .string(text)]
    case .image(let data, let mediaType):
      ["type": "image", "source": ["type": "base64", "media_type": .string(mediaType), "data": .string(data.base64EncodedString())]]
    case .document(let data, let mediaType):
      ["type": "document", "source": ["type": "base64", "media_type": .string(mediaType), "data": .string(data.base64EncodedString())]]
    }
  }
}
