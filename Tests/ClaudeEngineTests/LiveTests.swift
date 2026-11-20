import Foundation
import Testing
import ClaudeEngine

/// Runs one real turn with the installed CLI. Opt in with CLAUDE_ENGINE_LIVE=1; it uses your login and quota.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["CLAUDE_ENGINE_LIVE"] == "1"), .timeLimit(.minutes(2)))
struct LiveTests {
  @Test func realTurnWithPermissionPrompt() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "claude-engine-live-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    var options = SessionOptions(workingDirectory: directory)
    options.model = "haiku"
    let asked = Recorder<String>()
    let session = ClaudeSession(options: options) { request in
      await asked.set(request.toolName)
      return .allow()
    }
    var events = session.events.makeAsyncIterator()
    let info = try await session.start()

    #expect(!info.commands.isEmpty)
    #expect(!info.models.isEmpty)
    #expect(try await session.contextUsage(summary: true).maxTokens > 0)

    try await session.send("Use the Bash tool to run exactly: touch live.txt  Then reply with only the word done.")
    var result: ResultMessage?

    while let event = await events.next() {
      guard case .message(let message) = event, case .result(let finished) = message.kind else { continue }
      result = finished
      break
    }

    #expect(result?.isError == false)
    #expect(await asked.value == "Bash")
    #expect(FileManager.default.fileExists(atPath: directory.appending(path: "live.txt").path))
    #expect(await session.systemInit?.cwd.hasSuffix(directory.lastPathComponent) == true)
    await session.close()
    #expect(await session.exit?.code == 0)
  }
}
