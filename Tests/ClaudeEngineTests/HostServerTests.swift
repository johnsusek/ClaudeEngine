import Foundation
import Testing
@testable import ClaudeEngine

struct HostServerAnswerTests {
  let server = HostServer(name: "app", instructions: "Use show_file to show files.", tools: [
    HostTool(name: "echo", description: "Echoes its text.", inputSchema: ["type": "object", "properties": ["text": ["type": "string"]]]) { call in
      "\(try call.string("text")) \(call.toolUseId ?? "-")"
    },
    HostTool(name: "fail", description: "Always fails.") { _ in throw EngineError.missingArgument("path") },
    HostTool(name: "shot", description: "Returns an image.") { _ in HostToolResult("A 2 byte image.", images: [HostToolImage(data: Data([1, 2]), mimeType: "image/png")]) },
    HostTool(name: "bare", description: "Returns only an image.") { _ in HostToolResult("", images: [HostToolImage(data: Data([1, 2]), mimeType: "image/jpeg")]) }
  ])

  @Test func initializeEchoesVersionAndInstructions() async {
    let reply = await server.answer(["jsonrpc": "2.0", "id": 0, "method": "initialize", "params": ["protocolVersion": "2025-06-18"]])

    #expect(reply["id"] == 0)
    #expect(reply["result"]?["protocolVersion"] == "2025-06-18")
    #expect(reply["result"]?["capabilities"] == ["tools": [:]])
    #expect(reply["result"]?["instructions"] == "Use show_file to show files.")
  }

  @Test func notificationGetsEmptyResult() async {
    #expect(await server.answer(["jsonrpc": "2.0", "method": "notifications/initialized"]) == ["jsonrpc": "2.0", "result": [:], "id": 0])
  }

  @Test func listMarksToolsAlwaysLoaded() async {
    let tools = await server.answer(["jsonrpc": "2.0", "id": 1, "method": "tools/list"])["result"]?["tools"]?.array

    #expect(tools?.compactMap { $0["name"]?.string } == ["echo", "fail", "shot", "bare"])
    #expect(tools?.first?["_meta"] == ["anthropic/alwaysLoad": true])
    #expect(tools?.last?["inputSchema"] == ["type": "object", "properties": [:]])
  }

  @Test func callReturnsTextOrError() async {
    let echoed = await server.answer(["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": ["name": "echo", "arguments": ["text": "hi"], "_meta": ["claudecode/toolUseId": "toolu_1"]]])
    let failed = await server.answer(["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["name": "fail", "arguments": [:]]])
    let missing = await server.answer(["jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": ["name": "echo", "arguments": [:]]])

    #expect(echoed["result"] == ["content": [["type": "text", "text": "hi toolu_1"]]])
    #expect(failed["result"] == ["content": [["type": "text", "text": "Missing argument: path"]], "isError": true])
    #expect(missing["result"]?["isError"] == true)
  }

  @Test func callReturnsImagesAfterText() async {
    let shot = await server.answer(["jsonrpc": "2.0", "id": 7, "method": "tools/call", "params": ["name": "shot", "arguments": [:]]])

    #expect(shot["result"] == ["content": [["type": "text", "text": "A 2 byte image."], ["type": "image", "data": "AQI=", "mimeType": "image/png"]]])
  }

  @Test func imageOnlyResultHasNoTextBlock() async {
    let bare = await server.answer(["jsonrpc": "2.0", "id": 8, "method": "tools/call", "params": ["name": "bare", "arguments": [:]]])

    #expect(bare["result"] == ["content": [["type": "image", "data": "AQI=", "mimeType": "image/jpeg"]]])
  }

  @Test func unknownToolAndMethodAreErrors() async {
    let tool = await server.answer(["jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": ["name": "ghost"]])
    let method = await server.answer(["jsonrpc": "2.0", "id": 6, "method": "resources/list"])

    #expect(tool["error"]?["code"] == -32602)
    #expect(method["error"]?["code"] == -32601)
    #expect(method["id"] == 6)
  }
}

extension SessionTests {
  func hostReply(_ requestId: String) -> (SessionEvent) -> JSONValue? {
    { event in
      guard case .message(let message) = event, case .system("host_reply") = message.kind, message.fields?["reply"]?["request_id"]?.string == requestId else { return nil }
      return message.fields?["reply"]
    }
  }

  @Test func hostServerConnectsAndAnswersCalls() async throws {
    let calls = Recorder<String>()
    let server = HostServer(name: "app", tools: [HostTool(name: "show_file", description: "Shows a file.") { call in
      await calls.set(try call.string("path"))
      return "shown"
    }])
    let session = try makeSession(hostServers: [server])
    var events = session.events.makeAsyncIterator()
    try await session.start()
    let listed = try #require(await waitFor(&events, hostReply("mcp-list-app")))

    #expect(listed["response"]?["mcp_response"]?["result"]?["tools"]?.array?.first?["name"] == "show_file")

    try await session.send(#"host app show_file {"path": "/tmp/a.md"}"#)
    let called = try #require(await waitFor(&events, hostReply("mcp-call")))

    #expect(called["subtype"] == "success")
    #expect(called["response"]?["mcp_response"]?["result"] == ["content": [["type": "text", "text": "shown"]]])
    #expect(await calls.value == "/tmp/a.md")
    await session.close()
  }

  @Test func hostToolsJoinAllowedToolsUnlessTheyAsk() async throws {
    let server = HostServer(name: "app", tools: [
      HostTool(name: "show_file", description: "Shows a file.") { _ in "" },
      HostTool(name: "set_permission_mode", description: "Changes the mode.", asksPermission: true) { _ in "" }
    ])
    let arguments = try await makeSession(hostServers: [server]).launchArguments
    let flag = try #require(arguments.firstIndex(of: "--allowedTools"))

    #expect(arguments[flag + 1] == "mcp__app__show_file")
  }

  @Test func hostToolCheckDeniesBeforeAsking() async throws {
    let asked = Recorder<Bool>()
    let server = HostServer(name: "app", tools: [HostTool(name: "save", description: "Saves.", asksPermission: true, check: { input in
      guard input["name"] != nil else { throw EngineError.missingArgument("name") }
    }) { _ in "saved" }])
    let session = try makeSession(permissionHandler: { _ in
      await asked.set(true)
      return .allow()
    }, hostServers: [server])
    var events = session.events.makeAsyncIterator()
    try await session.start()
    try await session.send(#"host-ask app save {}"#)
    let reply = try #require(await waitFor(&events, hostReply("perm-host")))

    #expect(reply["response"] == ["behavior": "deny", "message": .string(EngineError.missingArgument("name").localizedDescription), "toolUseID": "toolu_8"])
    #expect(await asked.value == nil)
    #expect(await session.pendingPermissions.isEmpty)
    await session.close()
  }

  @Test func hostCallKnowsWhetherTheHandlerAllowedIt() async throws {
    let allowed = Recorder<Bool>()
    let server = HostServer(name: "app", tools: [HostTool(name: "save", description: "Saves.", asksPermission: true) { call in
      await allowed.set(call.wasAllowed)
      return "saved"
    }])
    let session = try makeSession(permissionHandler: { _ in .allow() }, hostServers: [server])
    var events = session.events.makeAsyncIterator()
    try await session.start()
    try await session.send(#"host-ask app save {"name": "a"}"#)
    _ = try #require(await waitFor(&events, hostReply("mcp-call")))

    #expect(await allowed.value == true)

    // The CLI ran this one without asking, as auto mode's classifier or an allow rule does.
    try await session.send(#"host app save {"name": "a"}"#)
    _ = try #require(await waitFor(&events, hostReply("mcp-call")))

    #expect(await allowed.value == false)
    await session.close()
  }

  @Test func hostPermissionCoversOnlyTheApprovedInput() async throws {
    let server = HostServer(name: "app", tools: [HostTool(name: "save", description: "Saves.", asksPermission: true) { call in
      "\(call.wasAllowed): \(try call.string("name"))"
    }])
    let session = try makeSession(permissionHandler: { _ in .allow(updatedInput: ["name": "confirmed"]) }, hostServers: [server])
    var events = session.events.makeAsyncIterator()
    try await session.start()

    try await session.send(#"host-ask app save {"name": "original"}"#)
    let permitted = try #require(await waitFor(&events, hostReply("mcp-call")))
    #expect(permitted["response"]?["mcp_response"]?["result"]?["content"]?.array?.first?["text"] == "true: confirmed")

    try await session.send(#"host-ask-changed app save {"name": "original"}"#)
    let changed = try #require(await waitFor(&events, hostReply("mcp-call")))
    #expect(changed["response"]?["mcp_response"]?["result"]?["content"]?.array?.first?["text"] == "false: changed after approval")
    await session.close()
  }

  @Test func unknownHostServerGetsErrorReply() async throws {
    let session = try makeSession(hostServers: [HostServer(name: "app", tools: [])])
    var events = session.events.makeAsyncIterator()
    try await session.start()
    try await session.send(#"host ghost show_file {}"#)
    let reply = try #require(await waitFor(&events, hostReply("mcp-call")))

    #expect(reply["subtype"] == "error")
    #expect(reply["error"] == "Unknown host server: ghost")
    await session.close()
  }

  @Test func mcpCancelStopsTheHandlerAndStillAnswers() async throws {
    let cancelled = Recorder<Bool>()
    let server = HostServer(name: "app", tools: [HostTool(name: "slow", description: "Waits.") { _ in
      do {
        try await Task.sleep(for: .seconds(30))
      } catch {
        await cancelled.set(true)
      }

      return "stopped"
    }])
    let session = try makeSession(hostServers: [server])
    var events = session.events.makeAsyncIterator()
    try await session.start()
    try await session.send("host-mcp-cancel")
    var withdrawn: String?

    let reply = await waitFor(&events) { event -> JSONValue? in
      if case .requestWithdrawn(let requestId) = event { withdrawn = requestId }
      return hostReply("mcp-slow")(event)
    }

    #expect(withdrawn == "mcp-slow")
    #expect(await cancelled.value == true)
    #expect(reply?["response"]?["mcp_response"]?["id"] == 3)
    await session.close()
  }

  @Test func aCallCancelledTwiceIsWithdrawnOnce() async throws {
    let server = HostServer(name: "app", tools: [HostTool(name: "slow", description: "Waits.") { _ in
      // Outlives its cancellation, so the later cancels still find the call.
      await Task.detached {
        do {
          try await Task.sleep(for: .seconds(1))
        } catch {
          Issue.record(error)
        }
      }.value

      return "late"
    }])
    let session = try makeSession(hostServers: [server])
    var events = session.events.makeAsyncIterator()
    try await session.start()
    try await session.send("host-mcp-cancel-twice")
    var withdrawn: [String] = []

    _ = await waitFor(&events) { event -> String? in
      if case .requestWithdrawn(let requestId) = event { withdrawn.append(requestId) }
      return resultText(event)
    }

    #expect(withdrawn == ["mcp-slow"])
    await session.close()
  }

  @Test func cancelledHostCallStopsHandlerWithoutReply() async throws {
    let cancelled = Recorder<Bool>()
    let server = HostServer(name: "app", tools: [HostTool(name: "slow", description: "Waits.") { _ in
      try? await Task.sleep(for: .seconds(30))
      await cancelled.set(Task.isCancelled)
      return "late"
    }])
    let session = try makeSession(hostServers: [server])
    var events = session.events.makeAsyncIterator()
    try await session.start()
    try await session.send("host-cancel")
    var withdrawn: String?
    var slowReplies = 0

    let result = await waitFor(&events) { event -> String? in
      if case .requestWithdrawn(let requestId) = event { withdrawn = requestId }
      if hostReply("mcp-slow")(event) != nil { slowReplies += 1 }
      return resultText(event)
    }

    try await session.send("after")
    _ = await waitFor(&events) { event -> String? in
      if hostReply("mcp-slow")(event) != nil { slowReplies += 1 }
      return resultText(event)
    }

    #expect(result == "cancelled")
    #expect(withdrawn == "mcp-slow")
    #expect(slowReplies == 0)
    #expect(await cancelled.value == true)
    await session.close()
  }
}
