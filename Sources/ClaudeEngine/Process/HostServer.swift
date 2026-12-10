import Foundation

/// An MCP server the host app runs in-process.
///
/// The CLI reaches it through `mcp_message` control requests, and the model sees its tools as `mcp__<name>__<tool>`.
/// Pass servers to ``ClaudeSession/init(options:permissionHandler:elicitationHandler:hostServers:)``.
///
/// @Snippet(path: "HostTools")
public struct HostServer: Sendable {
  /// The server name in tool names. Use letters, digits, `-` and `_`.
  public let name: String
  /// Added to the system prompt by the CLI, as any MCP server's instructions are.
  public let instructions: String?
  public let tools: [HostTool]

  /// Creates a server.
  ///
  /// - Parameters:
  ///   - name: The server name in tool names.
  ///   - instructions: Text the CLI adds to the system prompt.
  ///   - tools: The tools the server offers.
  public init(name: String, instructions: String? = nil, tools: [HostTool]) {
    self.name = name
    self.instructions = instructions
    self.tools = tools
  }

  /// Answers one JSON-RPC message from the CLI's MCP client. `wasAllowed` is set when the permission handler allowed this very call.
  func answer(_ message: JSONValue, wasAllowed: Bool = false) async -> JSONValue {
    // Notifications carry no id; the CLI still expects a reply to its control request.
    guard let id = message["id"] else { return ["jsonrpc": "2.0", "result": [:], "id": 0] }

    switch message["method"]?.string {
    case "initialize":
      var result: [String: JSONValue] = ["protocolVersion": message["params"]?["protocolVersion"] ?? "2025-11-25", "capabilities": ["tools": [:]], "serverInfo": ["name": .string(name), "version": "1"]]
      if let instructions { result["instructions"] = .string(instructions) }
      return ["jsonrpc": "2.0", "id": id, "result": .object(result)]
    case "ping":
      return ["jsonrpc": "2.0", "id": id, "result": [:]]
    case "tools/list":
      return ["jsonrpc": "2.0", "id": id, "result": ["tools": .array(tools.map(\.listing))]]
    case "tools/call":
      let params = message["params"]
      let toolName = params?["name"]?.string ?? ""

      guard let tool = tools.first(where: { $0.name == toolName }) else {
        return ["jsonrpc": "2.0", "id": id, "error": ["code": -32602, "message": .string("Unknown tool: \(toolName)")]]
      }

      let call = HostToolCall(arguments: params?["arguments"] ?? [:], toolUseId: params?["_meta"]?["claudecode/toolUseId"]?.string, wasAllowed: wasAllowed)

      do {
        let result = try await tool.handler(call)
        let images: [JSONValue] = result.images.map { ["type": "image", "data": .string($0.data.base64EncodedString()), "mimeType": .string($0.mimeType)] }
        // The CLI keeps an empty text block in the transcript, so an image-only result sends none.
        let text: [JSONValue] = result.text.isEmpty && !images.isEmpty ? [] : [["type": "text", "text": .string(result.text)]]
        var payload: [String: JSONValue] = ["content": .array(text + images)]
        payload["_meta"] = result.meta
        return ["jsonrpc": "2.0", "id": id, "result": .object(payload)]
      } catch {
        return ["jsonrpc": "2.0", "id": id, "result": ["content": [["type": "text", "text": .string(error.localizedDescription)]], "isError": true]]
      }
    default:
      return ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": .string("Method not found: \(message["method"]?.string ?? "")")]]
    }
  }
}

/// One tool a ``HostServer`` offers.
public struct HostTool: Sendable {
  public let name: String
  /// One sentence the model reads to decide when to call the tool.
  public let description: String
  /// JSON schema of the arguments object.
  public let inputSchema: JSONValue
  /// Sends each call through the permission handler. Other host tools run without asking.
  public let asksPermission: Bool
  /// For a tool that asks permission: throws what is wrong with a call's input, which goes back to the model as the denial before the permission handler sees the request.
  public let check: (@Sendable (JSONValue) throws -> Void)?
  /// Returns what the model gets back. A thrown error reaches the model as a failed call.
  public let handler: @Sendable (HostToolCall) async throws -> HostToolResult

  /// Creates a tool.
  ///
  /// - Parameters:
  ///   - name: The tool name after `mcp__<server>__`.
  ///   - description: One sentence the model reads to decide when to call the tool.
  ///   - inputSchema: JSON schema of the arguments object.
  ///   - asksPermission: Sends each call through the permission handler.
  ///   - check: Validates a call's input before the permission handler sees it; a thrown error is the denial.
  ///   - handler: Runs the call and returns what the model gets back.
  public init(name: String, description: String, inputSchema: JSONValue = ["type": "object", "properties": [:]], asksPermission: Bool = false, check: (@Sendable (JSONValue) throws -> Void)? = nil, handler: @escaping @Sendable (HostToolCall) async throws -> HostToolResult) {
    self.name = name
    self.description = description
    self.inputSchema = inputSchema
    self.asksPermission = asksPermission
    self.check = check
    self.handler = handler
  }

  // Always loaded, so the model sees host tools without a ToolSearch round trip.
  var listing: JSONValue { ["name": .string(name), "description": .string(description), "inputSchema": inputSchema, "_meta": ["anthropic/alwaysLoad": true]] }
}

/// What a host tool hands the model: text, then any images, such as a screenshot. A string literal makes a result of text alone.
public struct HostToolResult: Sendable, ExpressibleByStringInterpolation {
  public var text: String
  public var images: [HostToolImage]
  /// MCP `_meta` for the host, which the model never sees. The CLI hands it back as ``UserMessage/toolMeta``.
  public var meta: JSONValue?

  /// Creates a result.
  ///
  /// - Parameters:
  ///   - text: What the model reads.
  ///   - images: Images the model sees after the text.
  ///   - meta: Data for the host only.
  public init(_ text: String, images: [HostToolImage] = [], meta: JSONValue? = nil) {
    self.text = text
    self.images = images
    self.meta = meta
  }

  public init(stringLiteral value: String) { self.init(value) }
}

/// An image in a ``HostToolResult``.
public struct HostToolImage: Sendable {
  public let data: Data
  /// Such as `image/png`.
  public let mimeType: String

  public init(data: Data, mimeType: String) {
    self.data = data
    self.mimeType = mimeType
  }
}

/// One call to a ``HostTool``.
public struct HostToolCall: Sendable {
  /// The arguments object the model sent.
  public let arguments: JSONValue
  /// The `tool_use` block id, matching the tool row in the transcript.
  public let toolUseId: String?
  /// Whether the permission handler allowed this call. False when the CLI ran it without asking, through its permission mode, a rule or its classifier.
  public let wasAllowed: Bool

  /// Reads a required string argument.
  ///
  /// - Parameter key: The argument name.
  /// - Throws: ``EngineError/missingArgument(_:)`` when the argument is missing or not a string, which reaches the model as a failed call.
  public func string(_ key: String) throws -> String {
    guard let value = arguments[key]?.string else { throw EngineError.missingArgument(key) }
    return value
  }
}
