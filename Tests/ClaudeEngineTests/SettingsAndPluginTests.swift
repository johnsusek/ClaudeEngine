import Foundation
import Testing
@testable import ClaudeEngine

extension SessionTests {
  @Test func settingsMcpAndPluginControls() async throws {
    let session = try makeSession()
    var events = session.events.makeAsyncIterator()
    try await session.start()

    try await session.setFastMode(true)
    try await session.setOutputStyle("Explanatory")
    try await session.setEffort("low")
    #expect(try await session.settings()["effective"]?["fastMode"] == true)
    try await session.setMcpServerEnabled("files", enabled: false)
    try await session.reconnectMcpServer("files")
    await expectThrows(EngineError.controlError(subtype: "mcp_toggle", message: "Server not found: ghost", code: "unsupported_request")) {
      try await session.setMcpServerEnabled("ghost", enabled: true)
    }
    #expect(try await session.setMcpServers(["probe": ["type": "stdio", "command": "/bin/cat"]]) == McpSetServersResult(added: ["probe"], removed: [], errors: [:]))

    let reload = try await session.reloadPlugins()
    #expect(reload.plugins.map(\.name) == ["demo"])
    #expect(await session.commands.map(\.name) == ["fresh"])

    try await session.compact(instructions: "keep the API notes")
    let boundary = await waitFor(&events) { event -> JSONValue? in
      guard case .message(let message) = event, case .system("compact_boundary") = message.kind else { return nil }
      return message.fields
    }
    #expect(boundary?["instructions"] == "/compact keep the API notes")
    await session.close()
  }
}
