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
      return message.raw
    }
    #expect(boundary?["instructions"] == "/compact keep the API notes")
    await session.close()
  }
}

struct ClaudeCLITests {
  func makeCLI() throws -> ClaudeCLI {
    let script = try #require(Bundle.module.url(forResource: "fake_cli", withExtension: "py", subdirectory: "Fixtures"))
    return ClaudeCLI(installation: ClaudeInstallation(executable: script, searchPath: "/usr/bin:/bin"), workingDirectory: FileManager.default.temporaryDirectory)
  }

  @Test func decodesPluginCatalogAndMarketplaces() async throws {
    let cli = try makeCLI()
    let catalog = try await cli.plugins(includeAvailable: true)

    #expect(catalog.installed.map(\.id) == ["demo@market"])
    #expect(catalog.installed.first?.enabled == true)
    #expect(catalog.available.map(\.pluginId) == ["other@market"])
    #expect(catalog.raw["installed"]?.array?.first?["projectEnabled"] == false)
    #expect(try await cli.plugins().available.isEmpty)
    #expect(try await cli.marketplaces().map(\.repo) == ["owner/market"])
  }

  @Test func buildsSubcommandArguments() async throws {
    let cli = try makeCLI()

    #expect(try await cli.installPlugin("demo@market", scope: .project, acceptCommand: "abc")["argv"] == ["plugin", "install", "demo@market", "--json", "--scope", "project", "--accept-command", "abc"])
    let added = try await cli.runJSON(["mcp", "add-json", "--scope", "user", "web", #"{"type":"http","url":"https://x"}"#])
    #expect(added["path"] == "/usr/bin:/bin")
    #expect(try await cli.updatePlugin("demo")["argv"] == ["plugin", "update", "demo", "--json", "--scope", "user"])
  }

  @Test func failuresCarryStderr() async throws {
    let cli = try makeCLI()

    await #expect(throws: EngineError.commandFailed(command: "fake_cli.py plugin uninstall broken --scope user", stderr: "Plugin broken not found\n")) {
      try await cli.uninstallPlugin("broken")
    }
  }
}
