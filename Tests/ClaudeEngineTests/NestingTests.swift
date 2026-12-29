import Foundation
import Testing
@testable import ClaudeEngine

struct NestingTests {
  func nested(_ levels: Int) -> String { String(repeating: "[", count: levels) + "1" + String(repeating: "]", count: levels) }

  func nestedObjects(_ levels: Int) -> String { String(repeating: #"{"a":"#, count: levels) + "1" + String(repeating: "}", count: levels) }

  /// A detached task runs on a pool thread, whose small stack is the one a session decodes on.
  @Test func jsonAtTheLimitDecodesOnAPoolThread() async throws {
    for text in [nested(JSONValue.depthLimit), nestedObjects(JSONValue.depthLimit)] {
      try await Task.detached {
        let decoded = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))

        #expect(try decoded.encoded() == Data(text.utf8))
        #expect(try decoded.decode(JSONValue.self) == decoded)
        #expect(try JSONValue(parsing: Data(text.utf8)) == decoded)
      }.value
    }
  }

  @Test func deeperJsonThrows() async throws {
    for text in [nested(JSONValue.depthLimit + 1), nested(500), nestedObjects(JSONValue.depthLimit + 1), nestedObjects(500)] {
      await Task.detached {
        #expect(throws: JSONValue.TooDeep.self) { try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) }
        #expect(throws: JSONValue.TooDeep.self) { try JSONValue(parsing: Data(text.utf8)) }
      }.value
    }
  }

  @Test func bracketsInStringsAreNotNesting() throws {
    let text = String(repeating: #"[{\""#, count: 100)

    #expect(try JSONValue(parsing: JSONValue.string(text).encoded()) == .string(text))
  }

  @Test func onlyTheDeepValuesAreCut() throws {
    let limit = JSONValue.depthLimit
    let inside = String(repeating: "[", count: limit - 1)
    let text = #"{"a":\#(inside)1,[2,["]"]],"[",{}\#(String(repeating: "]", count: limit - 1)),"b":"]"}"#
    let cut = #"{"a":\#(inside)1,null,"[",null\#(String(repeating: "]", count: limit - 1)),"b":"]"}"#

    #expect(JSONValue.cuttingDeepValues(Data(text.utf8)) == Data(cut.utf8))
    #expect(JSONValue.cuttingDeepValues(Data(cut.utf8)) == nil)
  }

  @Test func aDeepToolResultKeepsItsMessage() async throws {
    let frame = #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":"Done."}]},"tool_use_result":{"structuredContent":\#(nested(300))}}"#
    let message = try await Task.detached { try JSONDecoder().decode(Message.self, from: Data(frame.utf8)) }.value
    guard case .user(let user) = message.kind else { Issue.record("not a user frame"); return }

    #expect(user.content == [.toolResult(toolUseId: "t1", content: [.text("Done.")], isError: false)])
    #expect(user.toolUseResult?.string == JSONValue.TooDeep().localizedDescription)
  }

  @Test func aDeepToolInputKeepsItsCall() async throws {
    let block = #"{"type":"tool_use","id":"t1","name":"mcp__app__draw","input":{"tree":\#(nestedObjects(300))}}"#
    let decoded = try await Task.detached { try JSONDecoder().decode(ContentBlock.self, from: Data(block.utf8)) }.value

    #expect(decoded == .toolUse(id: "t1", name: "mcp__app__draw", input: .string(JSONValue.TooDeep().localizedDescription)))
  }

  @Test func deepToolResultsInsideOneAnotherThrow() async throws {
    let open = #"{"type":"tool_result","tool_use_id":"t1","content":["#
    let block = String(repeating: open, count: 200) + String(repeating: "]}", count: 200)

    await Task.detached {
      _ = #expect(throws: JSONValue.TooDeep.self) { try JSONDecoder().decode(ContentBlock.self, from: Data(block.utf8)) }
    }.value
  }
}

extension SessionTests {
  @Test func aDeepHostCallIsRefused() async throws {
    let session = try makeSession(hostServers: [HostServer(name: "app", tools: [])])
    var events = session.events.makeAsyncIterator()
    try await session.start()

    // `JSONDecoder` itself stops at 512 levels, with an error of its own.
    for levels in [300, 600] {
      try await session.send("host-deep \(levels)")
      let reply = try #require(await waitFor(&events, hostReply("mcp-deep")))

      #expect(reply["subtype"] == "error")
      #expect(reply["error"]?.string == JSONValue.TooDeep().localizedDescription)
    }

    await session.close()
  }

  @Test func aResultTooDeepForTheDecoderStillArrives() async throws {
    let session = try makeSession()
    var events = session.events.makeAsyncIterator()
    try await session.start()
    try await session.send("deep-result")
    var arrived: UserMessage?

    _ = await waitFor(&events) { event -> String? in
      if case .message(let message) = event, case .user(let user) = message.kind { arrived = user }
      return resultText(event)
    }

    #expect(arrived?.content == [.toolResult(toolUseId: "toolu_1", content: [.text("Done.")], isError: false)])
    #expect(arrived?.toolUseResult?["kept"] == 1)
    await session.close()
  }

  @Test func aDeepReplyFailsItsRequest() async throws {
    let session = try makeSession()
    try await session.start()

    await expectThrows(EngineError.invalidResponse(JSONValue.TooDeep().localizedDescription)) { try await session.request("deep", timeout: .seconds(10)) }
    await session.close()
  }
}
