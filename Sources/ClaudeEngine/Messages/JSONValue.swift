import Foundation

/// Any JSON value. Used wherever the CLI sends data the engine does not model.
///
/// Literals build values directly, and the subscript and accessors read them without a cast:
///
/// ```swift
/// let schema: JSONValue = ["type": "object", "properties": ["path": ["type": "string"]]]
/// let type = schema["type"]?.string
/// ```
public enum JSONValue: Sendable, Hashable {
  case null
  case bool(Bool)
  case number(Double)
  case string(String)
  case array([JSONValue])
  case object([String: JSONValue])

  /// The value for `key`, or nil when this is not an object or has no such key.
  public subscript(key: String) -> JSONValue? {
    guard case .object(let fields) = self else { return nil }
    return fields[key]
  }

  public var string: String? { if case .string(let value) = self { value } else { nil } }
  public var number: Double? { if case .number(let value) = self { value } else { nil } }
  /// Nil for fractions and for numbers outside `Int`'s range.
  public var int: Int? { number.flatMap { Int(exactly: $0) } }
  public var bool: Bool? { if case .bool(let value) = self { value } else { nil } }
  public var array: [JSONValue]? { if case .array(let value) = self { value } else { nil } }
  public var object: [String: JSONValue]? { if case .object(let value) = self { value } else { nil } }

  /// Reads a required string argument from a tool's arguments object, such as one step of a batch.
  ///
  /// - Parameter key: The argument name.
  /// - Throws: ``EngineError/missingArgument(_:)`` when the argument is missing or not a string.
  public func string(_ key: String) throws -> String {
    guard let value = self[key]?.string else { throw EngineError.missingArgument(key) }
    return value
  }

  /// Parses JSON text. It is several times faster than decoding through `JSONDecoder`,
  /// whose `Codable` path has to try each kind of value in turn.
  ///
  /// - Parameter data: UTF-8 JSON text. Top-level fragments such as `"text"` or `3` are allowed.
  /// - Throws: The `JSONSerialization` error for malformed text.
  public init(parsing data: Data) throws {
    self.init(foundation: try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed))
  }

  /// Replaces every unpaired UTF-16 surrogate escape with `\ufffd`.
  ///
  /// Node writes lone surrogates (`\ud83d` without its low half, or a stray low half) when it cuts a string
  /// through an emoji, and Foundation's parsers reject them.
  ///
  /// - Parameter data: JSON text.
  /// - Returns: The repaired text, or nil when it had no lone surrogates.
  public static func repairingLoneSurrogates(_ data: Data) -> Data? {
    let backslash = UInt8(ascii: "\\")
    let bytes = [UInt8](data)
    guard bytes.contains(backslash) else { return nil }

    func unit(at index: Int) -> UInt16? {
      guard index + 5 < bytes.count, bytes[index] == backslash, bytes[index + 1] == UInt8(ascii: "u") else { return nil }
      return UInt16(String(decoding: bytes[index + 2..<index + 6], as: UTF8.self), radix: 16)
    }

    var repaired: [UInt8] = []
    repaired.reserveCapacity(bytes.count)
    var changed = false
    var index = 0

    while index < bytes.count {
      guard bytes[index] == backslash, index + 1 < bytes.count else {
        repaired.append(bytes[index])
        index += 1
        continue
      }

      // Any other escape, `\\` included, passes through whole so its second byte never starts an escape.
      guard let code = unit(at: index) else {
        repaired.append(contentsOf: bytes[index...index + 1])
        index += 2
        continue
      }

      if (0xD800...0xDBFF).contains(code), let low = unit(at: index + 6), (0xDC00...0xDFFF).contains(low) {
        repaired.append(contentsOf: bytes[index..<index + 12])
        index += 12
      } else if (0xD800...0xDFFF).contains(code) {
        repaired.append(contentsOf: Array(#"\ufffd"#.utf8))
        index += 6
        changed = true
      } else {
        repaired.append(contentsOf: bytes[index..<index + 6])
        index += 6
      }
    }

    return changed ? Data(repaired) : nil
  }

  private init(foundation value: Any) {
    switch value {
    case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID(): self = .bool(number.boolValue)
    case let number as NSNumber: self = .number(number.doubleValue)
    case let string as String: self = .string(string)
    case let array as [Any]: self = .array(array.map(JSONValue.init(foundation:)))
    case let object as [String: Any]: self = .object(object.mapValues(JSONValue.init(foundation:)))
    default: self = .null
    }
  }

  /// Decodes this value into a typed model.
  ///
  /// - Parameter type: The model type.
  /// - Throws: A `DecodingError` when the value does not fit the model.
  public func decode<Model: Decodable>(_ type: Model.Type) throws -> Model {
    try JSONDecoder().decode(type, from: JSONEncoder().encode(self))
  }

  /// Compact single-line JSON, safe to write as one NDJSON frame.
  public func encoded() throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
    return try encoder.encode(self)
  }
}

extension JSONValue: Codable {
  public init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()

    if container.decodeNil() {
      self = .null
    } else if let value = try? container.decode(Bool.self) {
      self = .bool(value)
    } else if let value = try? container.decode(Double.self) {
      self = .number(value)
    } else if let value = try? container.decode(String.self) {
      self = .string(value)
    } else if let value = try? container.decode([JSONValue].self) {
      self = .array(value)
    } else {
      self = .object(try container.decode([String: JSONValue].self))
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()

    switch self {
    case .null: try container.encodeNil()
    case .bool(let value): try container.encode(value)
    case .number(let value): try container.encode(value)
    case .string(let value): try container.encode(value)
    case .array(let value): try container.encode(value)
    case .object(let value): try container.encode(value)
    }
  }
}

extension JSONValue: ExpressibleByNilLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral, ExpressibleByStringLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
  public init(nilLiteral: ()) { self = .null }
  public init(booleanLiteral value: Bool) { self = .bool(value) }
  public init(integerLiteral value: Int) { self = .number(Double(value)) }
  public init(floatLiteral value: Double) { self = .number(value) }
  public init(stringLiteral value: String) { self = .string(value) }
  public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
  public init(dictionaryLiteral elements: (String, JSONValue)...) { self = .object(Dictionary(elements) { _, last in last }) }
}
