import Foundation

/// An MCP server the host app runs in-process. The CLI reaches it through `mcp_message`
/// control requests, and the model sees its tools as `mcp__<name>__<tool>`.
public struct HostServer: Sendable {
  public let name: String
  /// Added to the system prompt by the CLI, as any MCP server's instructions are.
  public let instructions: String?
  public let tools: [HostTool]

  public init(name: String, instructions: String? = nil, tools: [HostTool]) {
    self.name = name
    self.instructions = instructions
    self.tools = tools
  }

  /// Answers one JSON-RPC message from the CLI's MCP client.
  func answer(_ message: JSONValue) async -> JSONValue {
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

      let call = HostToolCall(arguments: params?["arguments"] ?? [:], toolUseId: params?["_meta"]?["claudecode/toolUseId"]?.string)

      do {
        let text = try await tool.handler(call)
        return ["jsonrpc": "2.0", "id": id, "result": ["content": [["type": "text", "text": .string(text)]]]]
      } catch {
        return ["jsonrpc": "2.0", "id": id, "result": ["content": [["type": "text", "text": .string(error.localizedDescription)]], "isError": true]]
      }
    default:
      return ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": .string("Method not found: \(message["method"]?.string ?? "")")]]
    }
  }
}

public struct HostTool: Sendable {
  public let name: String
  /// One sentence the model reads to decide when to call the tool.
  public let description: String
  /// JSON schema of the arguments object.
  public let inputSchema: JSONValue
  /// Sends each call through the permission handler. Other host tools run without asking.
  public let asksPermission: Bool
  /// Returns the text the model gets back. A thrown error reaches the model as a failed call.
  public let handler: @Sendable (HostToolCall) async throws -> String

  public init(name: String, description: String, inputSchema: JSONValue = ["type": "object", "properties": [:]], asksPermission: Bool = false, handler: @escaping @Sendable (HostToolCall) async throws -> String) {
    self.name = name
    self.description = description
    self.inputSchema = inputSchema
    self.asksPermission = asksPermission
    self.handler = handler
  }

  // Always loaded, so the model sees host tools without a ToolSearch round trip.
  var listing: JSONValue { ["name": .string(name), "description": .string(description), "inputSchema": inputSchema, "_meta": ["anthropic/alwaysLoad": true]] }
}

public struct HostToolCall: Sendable {
  public let arguments: JSONValue
  /// The `tool_use` block id, matching the tool row in the transcript.
  public let toolUseId: String?

  public func string(_ key: String) throws -> String {
    guard let value = arguments[key]?.string else { throw EngineError.missingArgument(key) }
    return value
  }
}
