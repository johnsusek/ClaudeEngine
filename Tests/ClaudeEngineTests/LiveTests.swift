import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Testing
import ClaudeEngine

/// Runs real turns with the installed CLI. Opt in with CLAUDE_ENGINE_LIVE=1; it uses your login and quota.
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

  @Test func imagesInAndOut() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "claude-engine-live-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let imageURL = directory.appending(path: "swatch.png")
    try writeSwatch(to: imageURL)

    var options = SessionOptions(workingDirectory: directory)
    options.model = "haiku"
    options.allowedTools = ["Read"]
    let session = ClaudeSession(options: options)
    var events = session.events.makeAsyncIterator()
    try await session.start()
    try await session.send([.text("Name the color of the attached image in one word. Then use the Read tool on swatch.png."), try .file(imageURL)])
    var sawImageResult = false
    var result: ResultMessage?

    while let event = await events.next() {
      guard case .message(let message) = event else { continue }

      if case .user(let user) = message.kind, case .toolResult(_, let content, _) = user.content.first {
        sawImageResult = sawImageResult || content.contains { if case .image(.base64(_, "image/png")) = $0 { true } else { false } }
      }

      guard case .result(let finished) = message.kind else { continue }
      result = finished
      break
    }

    #expect(result?.result?.lowercased().contains("red") == true)
    #expect(sawImageResult)
    await session.close()
  }

  func writeSwatch(to url: URL) throws {
    let context = try #require(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
    let image = try #require(context.makeImage())
    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
  }

  @Test func rewindRestoresEdits() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "claude-engine-live-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let notes = directory.appending(path: "notes.txt")
    try "original\n".write(to: notes, atomically: true, encoding: .utf8)

    var options = SessionOptions(workingDirectory: directory)
    options.model = "haiku"
    options.permissionMode = .acceptEdits
    options.enableFileCheckpointing = true
    let session = ClaudeSession(options: options)
    var events = session.events.makeAsyncIterator()
    try await session.start()
    let prompt = try await session.send("Use the Edit tool to replace original with changed in notes.txt. Do not use Bash. Then reply done.")
    var states: [SessionState] = []

    while let event = await events.next() {
      if case .stateChanged(let state) = event { states.append(state) }
      guard case .message(let message) = event, case .result = message.kind else { continue }
      break
    }

    #expect(try String(contentsOf: notes, encoding: .utf8) == "changed\n")
    #expect(states.first == .running)
    let preview = try await session.rewindFiles(to: prompt, dryRun: true)
    #expect(preview.filesChanged?.count == 1)
    try await session.rewindFiles(to: prompt)
    #expect(try String(contentsOf: notes, encoding: .utf8) == "original\n")
    await session.close()
  }

  @Test func realCatalogsDecode() async throws {
    let cli = ClaudeCLI(installation: try await ClaudeInstallation.locate(), workingDirectory: FileManager.default.temporaryDirectory)
    let catalog = try await cli.plugins(includeAvailable: true)

    #expect(!catalog.available.isEmpty)
    #expect(try await !cli.marketplaces().isEmpty)
    _ = try await cli.backgroundSessions(includeCompleted: true)
  }
}
