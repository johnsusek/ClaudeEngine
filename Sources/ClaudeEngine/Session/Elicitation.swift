import Foundation

/// An MCP server asking the user for input, either a form described by a JSON schema
/// or a URL to open (such as an OAuth page).
public struct ElicitationRequest: Sendable {
  /// What the server asks for.
  public enum Mode: String, Sendable {
    /// Values for the fields in ``ElicitationRequest/requestedSchema``.
    case form
    /// A visit to ``ElicitationRequest/url``.
    case url
  }

  public let requestId: String
  /// The MCP server asking.
  public let serverName: String
  /// What the server tells the user.
  public let message: String
  public let mode: Mode
  /// The page to open in URL mode.
  public let url: String?
  /// The server's id for a URL-mode request, which its completion notice repeats.
  public let elicitationId: String?
  /// A JSON schema object whose properties are the form fields.
  public let requestedSchema: JSONValue?
  /// Field order for ``requestedSchema`` properties.
  public let propertyOrder: [String]?
  public let title: String?
  public let displayName: String?
  public let description: String?
  /// The full request.
  public let raw: JSONValue

  init(requestId: String, request: JSONValue) {
    self.requestId = requestId
    serverName = request["mcp_server_name"]?.string ?? ""
    message = request["message"]?.string ?? ""
    mode = request["mode"]?.string.flatMap(Mode.init) ?? .form
    url = request["url"]?.string
    elicitationId = request["elicitation_id"]?.string
    requestedSchema = request["requested_schema"]
    propertyOrder = request["property_order"]?.array?.compactMap(\.string)
    title = request["title"]?.string
    displayName = request["display_name"]?.string
    description = request["description"]?.string
    raw = request
  }
}

/// An ``ElicitationHandler``'s answer.
public enum ElicitationResponse: Sendable, Hashable {
  /// `content` holds the form values; empty for URL mode.
  case accept(content: [String: JSONValue] = [:])
  /// The user said no.
  case decline
  /// The user dismissed the request without answering.
  case cancel

  var json: JSONValue {
    switch self {
    case .accept(let content): ["action": "accept", "content": .object(content)]
    case .decline: ["action": "decline"]
    case .cancel: ["action": "cancel"]
    }
  }
}

/// Answers MCP servers' requests for user input. The CLI waits until it returns.
public typealias ElicitationHandler = @Sendable (ElicitationRequest) async -> ElicitationResponse
