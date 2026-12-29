import Foundation
import Testing
@testable import ClaudeEngine

struct MediaTests {
  @Test func toolResultImagesDecode() throws {
    let png = Data([0x89, 0x50, 0x4E, 0x47])
    let frame: JSONValue = ["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "t1", "content": [["type": "text", "text": "Read image"], ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": .string(png.base64EncodedString())]]]]]]]
    let message = try frame.decode(Message.self)
    guard case .user(let user) = message.kind, case .toolResult(_, let content, false) = user.content.first else {
      Issue.record("expected a tool result")
      return
    }

    #expect(content == [.text("Read image"), .image(.base64(png, mediaType: "image/png"))])
    #expect(content.text == "Read image")
  }

  @Test func filesBecomeImageOrDocumentBlocks() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let bytes = Data([1, 2, 3])

    for name in ["a.png", "b.JPG", "c.pdf", "d.txt"] { try bytes.write(to: directory.appending(path: name)) }

    #expect(try InputBlock.file(directory.appending(path: "a.png")) == .image(bytes, mediaType: "image/png"))
    #expect(try InputBlock.file(directory.appending(path: "b.JPG")) == .image(bytes, mediaType: "image/jpeg"))
    #expect(try InputBlock.file(directory.appending(path: "c.pdf")) == .document(bytes, mediaType: "application/pdf"))
    #expect(throws: EngineError.unsupportedAttachment(directory.appending(path: "d.txt").path)) { try InputBlock.file(directory.appending(path: "d.txt")) }
  }
}

struct PlanUsageTests {
  func usage(rateLimits: JSONValue) throws -> PlanUsage {
    let session: JSONValue = ["total_cost_usd": 0, "total_api_duration_ms": 0, "total_duration_ms": 0, "total_lines_added": 0, "total_lines_removed": 0]
    return try JSONValue.object(["session": session, "rate_limits": rateLimits]).decode(PlanUsage.self)
  }

  @Test func malformedRateLimitsThrowAndAbsentOnesDoNot() throws {
    #expect(try usage(rateLimits: nil).limits.isEmpty)
    #expect(throws: DecodingError.self) { try usage(rateLimits: "none") }
  }
}

extension SessionTests {
  @Test func attachmentsAreSentAsBase64Blocks() async throws {
    let session = try makeSession()
    var events = session.events.makeAsyncIterator()
    try await session.start()
    try await session.send([.text("look"), .image(Data([7, 8]), mediaType: "image/gif"), .document(Data([9]), mediaType: "application/pdf")])

    let blocks = await waitFor(&events) { event -> JSONValue? in
      guard case .message(let message) = event, case .system("attachments") = message.kind else { return nil }
      return message.fields?["blocks"]
    }

    #expect(blocks == [
      ["type": "image", "source": ["type": "base64", "media_type": "image/gif", "data": .string(Data([7, 8]).base64EncodedString())]],
      ["type": "document", "source": ["type": "base64", "media_type": "application/pdf", "data": .string(Data([9]).base64EncodedString())]]
    ])
    await session.close()
  }

  @Test func initiatorGoesOutWithTheMessage() async throws {
    let session = try makeSession()
    var events = session.events.makeAsyncIterator()
    try await session.start()
    try await session.send("continue", initiator: .quitAutoResume)

    let initiator = await waitFor(&events) { event -> JSONValue? in
      guard case .message(let message) = event, case .system("initiator") = message.kind else { return nil }
      return message.fields?["initiator"]
    }

    #expect(initiator == "quit-auto-resume")
    await session.close()
  }

  @Test func commandsFollowCommandsChanged() async throws {
    let session = try makeSession()
    var events = session.events.makeAsyncIterator()
    try await session.start()
    #expect(await session.commands.map(\.name) == ["compact"])
    try await session.send("commands")
    _ = await waitFor(&events, resultText)

    #expect(await session.commands.map(\.name) == ["compact", "review"])
    #expect(await session.commands.last?.aliases == ["r"])
    await session.close()
  }

  @Test func usageDecodesLimits() async throws {
    let session = try makeSession()
    try await session.start()
    let usage = try await session.usage()

    #expect(usage.session.totalLinesAdded == 3)
    #expect(usage.subscriptionType == "max")
    #expect(usage.limits.map(\.kind) == ["session", "weekly_scoped"])
    #expect(usage.limits[1].scopeName == "Opus")
    #expect(usage.limits[1].isActive == false)
    #expect(usage.raw["rate_limits"]?["five_hour"]?["utilization"] == 30)
    #expect(usage.credits == PlanUsage.Credits(spent: 10.74, cap: 500, severity: "normal", isCapReached: false))
    #expect(usage.credits?.remaining == 489.26)
    await session.close()
  }
}
