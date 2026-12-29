import Foundation
import Testing
@testable import ClaudeEngine

@Suite(.timeLimit(.minutes(1)))
struct SessionTests {
  func makeSession(permissionHandler: PermissionHandler? = nil, elicitationHandler: ElicitationHandler? = nil, hostServers: [HostServer] = [], configure: (inout SessionOptions) -> Void = { _ in }) throws -> ClaudeSession {
    let script = try #require(Bundle.module.url(forResource: "fake_claude", withExtension: "py", subdirectory: "Fixtures"))
    var options = SessionOptions(workingDirectory: FileManager.default.temporaryDirectory)
    options.installation = ClaudeInstallation(executable: script, searchPath: "/usr/bin:/bin")
    configure(&options)
    return ClaudeSession(options: options, permissionHandler: permissionHandler, elicitationHandler: elicitationHandler, hostServers: hostServers)
  }

  /// Reads events until `match` returns a value.
  func waitFor<Value>(_ events: inout AsyncStream<SessionEvent>.Iterator, _ match: (SessionEvent) -> Value?) async -> Value? {
    while let event = await events.next() {
      if let value = match(event) { return value }
    }

    return nil
  }

  func resultText(_ event: SessionEvent) -> String? {
    guard case .message(let message) = event, case .result(let result) = message.kind else { return nil }
    return result.result
  }

  @Test func startReturnsInitializeInfo() async throws {
    let session = try makeSession()
    let info = try await session.start()

    #expect(info.commands.map(\.name) == ["compact"])
    #expect(info.account.email == "test@example.com")
    #expect(info.claudeCodeVersion == "9.9.9")
    #expect(await session.initializeInfo?.models.first?.value == "default")
    await expectThrows(EngineError.alreadyStarted) { try await session.start() }
    await session.close()
  }

  @Test func turnStreamsMessages() async throws {
    let session = try makeSession()
    var events = session.events.makeAsyncIterator()
    try await session.start()
    let uuid = try await session.send("hello", uuid: "aaaaaaaa-0000-0000-0000-000000000001")
    var seen: [String] = []

    let result = await waitFor(&events) { event -> String? in
      guard case .message(let message) = event else { return nil }

      switch message.kind {
      case .systemInit: seen.append("init")
      case .streamEvent(let stream):
        if case .contentBlockDelta(0, .text("echo: ")) = stream.event { seen.append("delta") }
      case .assistant(let assistant):
        if case .text("echo: hello") = assistant.message.content.first { seen.append("assistant") }
      default: break
      }

      return resultText(event)
    }

    #expect(uuid == "aaaaaaaa-0000-0000-0000-000000000001")
    #expect(result == "echo: hello")
    #expect(seen == ["init", "delta", "assistant"])
    #expect(await session.systemInit?.sessionId == "11111111-2222-3333-4444-555555555555")
    await session.close()
  }

  @Test func promptSuggestionsFollowTurnsUntilPaused() async throws {
    let session = try makeSession(configure: { $0.promptSuggestions = true })
    var events = session.events.makeAsyncIterator()
    try await session.start()
    try await session.send("hello")

    let suggestion = await waitFor(&events) { event -> String? in
      guard case .message(let message) = event, case .promptSuggestion(let text) = message.kind else { return nil }
      return text
    }

    #expect(suggestion == "after echo: hello")
    try await session.setPromptSuggestionsPaused(true)
    try await session.send("again")
    var suggested = false

    _ = await waitFor(&events) { event -> String? in
      if case .message(let message) = event, case .promptSuggestion = message.kind { suggested = true }
      return resultText(event)
    }

    #expect(!suggested)
    await session.close()
  }

  @Test func initializeCarriesOnlyTheFlagsThatAreOn() {
    var options = SessionOptions(workingDirectory: FileManager.default.temporaryDirectory)
    #expect(options.initializeFields(hostServers: []).isEmpty)
    options.promptSuggestions = true
    options.agentProgressSummaries = true
    #expect(options.initializeFields(hostServers: ["app"]) == ["sdkMcpServers": ["app"], "promptSuggestions": true, "agentProgressSummaries": true])
  }

  @Test func allowSendsDecisionAndChosenRule() async throws {
    let recorded = Recorder<PermissionRequest>()
    let session = try makeSession { request in
      await recorded.set(request)
      return .allow(updatedPermissions: [request.suggestions[0]])
    }
    var events = session.events.makeAsyncIterator()
    try await session.start()
    try await session.send("permission")
    let reply = try #require(await waitFor(&events, toolResultReply))
    let request = try #require(await recorded.value)

    #expect(request.toolName == "Bash")
    #expect(request.suggestions.count == 2)
    #expect(request.suggestions[1] == .setMode(.acceptEdits, destination: .session))
    #expect(reply["subtype"] == "success")
    #expect(reply["request_id"] == "perm-1")
    #expect(reply["response"]?["behavior"] == "allow")
    #expect(reply["response"]?["updatedInput"] == ["command": "touch x"])
    #expect(reply["response"]?["toolUseID"] == "toolu_1")
    #expect(reply["response"]?["updatedPermissions"]?.array?.first?["type"] == "addRules")
    await session.close()
  }

  @Test func answersAQuestion() async throws {
    let session = try makeSession { request in .answer([request.questions[0].question: "Full", request.questions[1].question: "Intro, End"], to: request) }
    var events = session.events.makeAsyncIterator()
    try await session.start()
    try await session.send("question")
    let reply = try #require(await waitFor(&events, toolResultReply))

    #expect(reply["response"]?["behavior"] == "allow")
    #expect(reply["response"]?["updatedInput"]?["answers"] == ["Which format?": "Full", "Which parts?": "Intro, End"])
    #expect(reply["response"]?["updatedInput"]?["questions"]?.array?.count == 2)
    await session.close()
  }

  @Test func denyCanInterrupt() async throws {
    let session = try makeSession { _ in .deny(message: "Not now", interrupt: true) }
    var events = session.events.makeAsyncIterator()
    try await session.start()
    try await session.send("permission")
    let reply = try #require(await waitFor(&events, toolResultReply))

    #expect(reply["response"] == ["behavior": "deny", "message": "Not now", "interrupt": true, "toolUseID": "toolu_1"])
    await session.close()
  }

  @Test func withdrawnPermissionCancelsHandlerWithoutReply() async throws {
    let cancelled = Recorder<Bool>()
    let session = try makeSession { _ in
      try? await Task.sleep(for: .seconds(30))
      await cancelled.set(Task.isCancelled)
      return .deny(message: "late")
    }
    var events = session.events.makeAsyncIterator()
    try await session.start()
    try await session.send("withdraw")
    var withdrawn: String?

    let firstResult = await waitFor(&events) { event -> String? in
      if case .requestWithdrawn(let requestId) = event { withdrawn = requestId }
      return resultText(event)
    }

    try await session.send("after")
    var hostReplies = 0

    let secondResult = await waitFor(&events) { event -> String? in
      if case .message(let message) = event, case .system("host_reply") = message.kind { hostReplies += 1 }
      return resultText(event)
    }

    #expect(firstResult == "withdrawn")
    #expect(withdrawn == "perm-2")
    #expect(secondResult == "echo: after")
    #expect(hostReplies == 0)
    #expect(await cancelled.value == true)
    await session.close()
  }

  @Test func controlRequestsResolveOutOfOrder() async throws {
    let session = try makeSession()
    try await session.start()
    async let usage = session.contextUsage()
    async let servers = session.mcpStatus()

    #expect(try await servers == [McpServerStatus(name: "files", status: "connected", error: nil, scope: nil, source: nil, tools: nil)])
    #expect(try await usage.totalTokens == 120)
    #expect(try await session.interrupt().stillQueued == ["q-1"])
    #expect(try await session.cancelQueued("q-1"))
    #expect(try await !session.cancelQueued("q-2"))
    try await session.setModel("opus")
    try await session.setMaxThinkingTokens(nil)
    try await session.setPermissionMode(.plan)
    #expect(try await session.request("set_model", ["model": nil])["echo"] == ["subtype": "set_model", "model": nil])
    await session.close()
  }

  @Test func controlErrorsAndTimeoutsThrow() async throws {
    let session = try makeSession()
    try await session.start()

    await expectThrows(EngineError.controlError(subtype: "bogus", message: "Unsupported control request subtype: bogus", code: "unsupported_request")) {
      try await session.request("bogus")
    }
    await expectThrows(EngineError.timeout(subtype: "slow")) {
      try await session.request("slow", timeout: .milliseconds(200))
    }
    await session.close()
  }

  @Test func unsupportedInboundRequestGetsErrorReply() async throws {
    let session = try makeSession()
    var events = session.events.makeAsyncIterator()
    try await session.start()
    try await session.send("mystery")
    var unhandled: JSONValue?

    let reply = await waitFor(&events) { event -> JSONValue? in
      if case .unhandledControlRequest(let frame) = event { unhandled = frame }
      guard case .message(let message) = event, case .system("host_reply") = message.kind else { return nil }
      return message.fields?["reply"]
    }

    #expect(unhandled?["request"]?["subtype"] == "mystery")
    #expect(reply?["subtype"] == "error")
    #expect(reply?["request_id"] == "ask-1")
    await session.close()
  }

  @Test func crashFailsPendingRequestsAndEndsEvents() async throws {
    let session = try makeSession()
    var events = session.events.makeAsyncIterator()
    try await session.start()
    let slow = Task { try await session.request("slow") }
    try await Task.sleep(for: .milliseconds(100))
    try await session.send("crash")

    let processExit = await waitFor(&events) { event -> ProcessExit? in
      guard case .exited(let processExit) = event else { return nil }
      return processExit
    }

    #expect(processExit?.code == 3)
    #expect(processExit?.stderr == "warming up\nfatal: boom")
    #expect(await events.next().map { _ in true } == nil)
    await expectThrows(EngineError.processExited(code: 3, signaled: false, stderr: "warming up\nfatal: boom")) { _ = try await slow.value }
    await expectThrows(EngineError.notRunning) { try await session.send("again") }
  }

  @Test func oddFramesStayVisible() async throws {
    let session = try makeSession()
    var events = session.events.makeAsyncIterator()
    try await session.start()
    try await session.send("odd")
    var unknownTypes: [String] = []
    var problems: [String] = []

    let result = await waitFor(&events) { event -> String? in
      if case .message(let message) = event, case .unknown(let type) = message.kind { unknownTypes.append(type) }
      if case .protocolError(let detail, _) = event { problems.append(detail) }
      return resultText(event)
    }

    #expect(result == "odd")
    #expect(unknownTypes == ["brand_new_type", "assistant"])
    #expect(problems.count == 2)
    #expect(problems.contains { $0.hasPrefix("Could not decode assistant") })
    #expect(problems.contains { $0.hasPrefix("Invalid JSON") })
    await session.close()
  }

  @Test func aCutSurrogateInAnOddFrameStillReachesTheHost() async throws {
    let session = try makeSession()
    var events = session.events.makeAsyncIterator()
    try await session.start()
    try await session.send("surrogate")
    var odd: JSONValue?
    var problems: [String] = []

    _ = await waitFor(&events) { event -> String? in
      if case .message(let message) = event, case .unknown("assistant") = message.kind { odd = message.fields }
      if case .protocolError(let detail, _) = event { problems.append(detail) }
      return resultText(event)
    }

    #expect(odd?["message"] == "cut \u{FFFD}")
    #expect(problems.count == 1)
    #expect(problems.first?.hasPrefix("Could not decode assistant") == true)
    await session.close()
  }

  @Test func aProcessThatDiesAtOnceSaysWhy() async throws {
    let script = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try Data("#!/bin/sh\necho 'no interpreter' >&2\nexit 7\n".utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

    // Which of the launch, the send and the exit comes first varies from run to run.
    for _ in 0..<25 {
      let session = try makeSession(configure: { $0.installation = ClaudeInstallation(executable: script, searchPath: "/usr/bin:/bin") })
      await expectThrows(EngineError.processExited(code: 7, signaled: false, stderr: "no interpreter")) { try await session.start() }
    }

    try FileManager.default.removeItem(at: script)
  }

  @Test func closeWaitsForALaunchUnderWay() async throws {
    for _ in 0..<10 {
      let session = try makeSession()
      let starting = Task { try await session.start() }

      while await session.launching == nil, await session.initializeInfo == nil { await Task.yield() }

      await session.close()
      #expect(await session.exit != nil)

      do {
        _ = try await starting.value
      } catch EngineError.notRunning {
      } catch EngineError.processExited {
      }
    }
  }

  @Test func droppedSessionCancelsItsHandlers() async throws {
    let (asked, asking) = AsyncStream.makeStream(of: Void.self)
    let (cancelled, cancelling) = AsyncStream.makeStream(of: Void.self)
    var session: ClaudeSession? = try makeSession { _ in
      asking.finish()

      do {
        try await Task.sleep(for: .seconds(30))
      } catch {
        cancelling.yield()
      }

      cancelling.finish()
      return .deny(message: "late")
    }
    try await session?.start()
    try await session?.send("permission")
    for await _ in asked {}

    session = nil
    var cancellations = 0
    for await _ in cancelled { cancellations += 1 }

    #expect(cancellations == 1)
  }

  @Test func sendsThrowOnceStdinIsClosed() async throws {
    let transport = try await Transport.launch(executable: URL(filePath: "/bin/sh"), arguments: ["-c", "exec 0<&-; exec sleep 20"], environment: [:], workingDirectory: FileManager.default.temporaryDirectory, onLine: { _ in }, onStderr: { _ in }, onExit: { _, _ in })
    var failure: (any Error)?

    for _ in 0..<200 where failure == nil {
      do {
        try transport.send(["type": "user"])
        try await Task.sleep(for: .milliseconds(25))
      } catch {
        failure = error
      }
    }

    transport.terminate()
    #expect(failure as? EngineError == .notRunning)
    await transport.waitForExit()
  }

  @Test func closeEndsCleanly() async throws {
    let session = try makeSession()
    var events = session.events.makeAsyncIterator()
    try await session.start()
    await session.close()

    let processExit = await waitFor(&events) { event -> ProcessExit? in
      guard case .exited(let processExit) = event else { return nil }
      return processExit
    }

    #expect(processExit?.code == 0)
    #expect(await session.exit?.code == 0)
  }

  @Test func closeRejectsSendsAndTerminatesAfterTimeout() async throws {
    let session = try makeSession()
    try await session.start()
    try await session.send("linger")
    let clock = ContinuousClock()
    let started = clock.now
    let closing = Task { await session.close(timeout: .milliseconds(500)) }
    try await Task.sleep(for: .milliseconds(100))

    await expectThrows(EngineError.notRunning) { try await session.send("late") }
    await expectThrows(EngineError.notRunning) { _ = try await session.mcpStatus() }
    await closing.value
    let processExit = try #require(await session.exit)

    #expect(clock.now - started < .seconds(10))
    #expect(processExit.code != 0)
  }

  @Test func missingWorkingDirectoryThrowsAReadableError() async throws {
    let session = try makeSession(configure: { $0.workingDirectory = URL(filePath: "/nonexistent-claude-engine-folder") })

    do {
      try await session.start()
      Issue.record("expected a launch failure")
    } catch let error as EngineError {
      guard case .subprocessFailed = error else {
        Issue.record("unexpected \(error)")
        return
      }

      #expect(error.localizedDescription.contains("/nonexistent-claude-engine-folder"))
    }
  }

  @Test func exitResetsState() async throws {
    let session = try makeSession { _ in
      try? await Task.sleep(for: .seconds(30))
      return .deny(message: "late")
    }
    var events = session.events.makeAsyncIterator()
    try await session.start()
    try await session.send("permission")
    var states: [SessionState] = []

    let exited = await waitFor(&events) { event -> Bool? in
      if case .stateChanged(let state) = event { states.append(state) }
      if case .stateChanged(.requiresAction) = event { Task { await session.close() } }
      guard case .exited = event else { return nil }
      return true
    }

    #expect(exited == true)
    #expect(states == [.running, .requiresAction, .idle])
    #expect(await session.state == .idle)
  }

  @Test func droppedSessionEndsEvents() async throws {
    var session: ClaudeSession? = try makeSession()
    var events = try #require(session?.events).makeAsyncIterator()
    try await session?.start()
    session = nil

    let processExit = await waitFor(&events) { event -> ProcessExit? in
      guard case .exited(let processExit) = event else { return nil }
      return processExit
    }

    #expect(processExit?.failure == "The session was deallocated.")
    #expect(await events.next().map { _ in true } == nil)
  }

  func toolResultReply(_ event: SessionEvent) -> JSONValue? {
    guard case .message(let message) = event, case .user(let user) = message.kind, case .toolResult(_, let content, _) = user.content.first else { return nil }
    return try? JSONDecoder().decode(JSONValue.self, from: Data(content.text.utf8))
  }
}

actor Recorder<Value: Sendable> {
  private(set) var value: Value?
  func set(_ newValue: Value) { value = newValue }
}

func expectThrows(_ expected: EngineError, sourceLocation: SourceLocation = #_sourceLocation, _ body: () async throws -> Void) async {
  do {
    try await body()
    Issue.record("expected \(expected)", sourceLocation: sourceLocation)
  } catch let error as EngineError {
    #expect(error == expected, sourceLocation: sourceLocation)
  } catch {
    Issue.record("unexpected \(error)", sourceLocation: sourceLocation)
  }
}
