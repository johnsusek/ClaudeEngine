import Foundation
import Subprocess

/// Everything ``ClaudeSession/events`` yields, in the order the CLI produced it.
public enum SessionEvent: Sendable {
  /// A decoded stream-json frame: assistant and user turns, partial output, results and system notices.
  case message(Message)
  /// One line the CLI wrote to stderr.
  case stderr(String)
  /// The CLI withdrew a permission, elicitation or host tool request; the handler's task was cancelled.
  case requestWithdrawn(requestId: String)
  /// A control request the engine cannot serve. It was answered with an error.
  case unhandledControlRequest(JSONValue)
  /// A frame that failed to parse or decode. Decodable-but-unmodeled frames still arrive as ``message(_:)``.
  case protocolError(String, frame: String)
  /// The CLI went idle, started running, or is waiting on the host (a permission prompt).
  case stateChanged(SessionState)
  /// Always the last event.
  case exited(ProcessExit)
}

/// What the CLI is doing, from its `session_state_changed` frames.
public enum SessionState: String, Sendable {
  /// Waiting for a prompt.
  case idle
  /// Running a turn.
  case running
  /// Waiting on the host, such as a permission or elicitation handler.
  case requiresAction = "requires_action"
}

/// Who started a turn the user did not type, for ``ClaudeSession/send(_:uuid:initiator:)-([InputBlock],_,_)``. The CLI maps it to the
/// transcript's `turnOrigin`.
public enum TurnInitiator: String, Sendable {
  /// A scheduled task fired. Recorded as `scheduled`.
  case scheduledTask = "scheduled-task"
  /// The host resumes a turn that the computer's sleep cut off. Recorded as `auto_continuation`.
  case sleepAutoResume = "sleep-auto-resume"
  /// The host resumes a turn that quitting the app cut off. Recorded as `auto_continuation`.
  case quitAutoResume = "quit-auto-resume"
  /// The host resumes a turn that a remote restart cut off. Recorded as `auto_continuation`.
  case remoteRestartAutoResume = "remote-restart-auto-resume"
  /// A CI watch reports back. Recorded as `auto_continuation`.
  case ciMonitor = "ci-monitor"
  /// Another session sent the prompt. Recorded as `peer`.
  case dispatch
}

/// How the CLI process ended, carried by ``SessionEvent/exited(_:)`` and ``ClaudeSession/exit``.
public struct ProcessExit: Sendable, Hashable {
  /// The exit status, or nil when a signal ended the process or it never ran.
  public let code: Int32?
  /// The signal that ended the process.
  public let signal: Int32?
  /// Set when the process failed to run or was torn down rather than exiting on its own.
  public let failure: String?
  /// The last lines the CLI wrote to stderr.
  public let stderr: String
}

/// One persistent `claude` process speaking stream-json and the control protocol.
///
/// Create a session with ``SessionOptions``, read ``events`` from a task, call ``start()``, then send prompts.
/// A session runs one process; after ``SessionEvent/exited(_:)``, create a new session with
/// ``SessionOptions/resume`` to continue the conversation.
///
/// @Snippet(path: "QuickStart")
public actor ClaudeSession {
  /// Every event the session produces. ``SessionEvent/exited(_:)`` is always last, and the stream finishes after it.
  public nonisolated let events: AsyncStream<SessionEvent>
  /// The options the process launched with.
  public nonisolated let options: SessionOptions
  /// The `initialize` reply, set once ``start()`` returns.
  public private(set) var initializeInfo: InitializeInfo?
  /// Slash commands and skills, kept current from `system/commands_changed`.
  public private(set) var commands: [SlashCommand] = []
  /// Arrives with the first turn, not at launch.
  public private(set) var systemInit: SystemInit?
  /// How the process ended; nil while it runs.
  public private(set) var exit: ProcessExit?
  /// `exit` as the error requests fail with.
  private var exitError: EngineError?
  /// The CLI's last reported state.
  public private(set) var state = SessionState.idle
  /// Permission prompts the handler has not answered yet, oldest first.
  public var pendingPermissions: [PermissionRequest] { permissionOrder.compactMap { pendingPermissionRequests[$0] } }

  private struct PendingRequest {
    let subtype: String
    let continuation: CheckedContinuation<JSONValue, any Error>
    let timeout: Task<Void, Never>
  }

  private let eventSink: AsyncStream<SessionEvent>.Continuation
  private let permissionHandler: PermissionHandler?
  private let elicitationHandler: ElicitationHandler?
  private let hostServers: [HostServer]
  private var transport: Transport?
  /// Locates and launches the CLI; nil before `start()` and once `transport` is set. `close()` cancels it.
  private(set) var launching: Task<Void, any Error>?
  private var started = false
  /// Set by `close()`, so a `start()` still locating or launching the CLI stops instead of leaving it running.
  private var isClosing = false
  /// Counts `commands_changed` messages, so a reply that carries an older list does not overwrite a newer one.
  private var commandChanges = 0
  /// Requests given up by timeout or cancellation, whose late replies are expected.
  private var abandoned: Set<String> = []
  /// Ids of control requests this session answered; `--replay-user-messages` echoes each answer back once.
  private var answered: Set<String> = []
  private var pending: [String: PendingRequest] = [:]
  /// A handler answering a CLI request. For a host server's message, `server` and `messageId` name it in MCP's terms.
  private struct HostTask {
    let task: Task<Void, Never>
    var server: String?
    var messageId: JSONValue?
  }

  /// Handlers answering CLI requests, by request id.
  private var hostTasks: [String: HostTask] = [:]
  private var pendingPermissionRequests: [String: PermissionRequest] = [:]
  private var permissionOrder: [String] = []
  private struct HostApproval {
    let requestId: String
    let toolName: String
    let input: Data
  }

  private var allowedHostCalls: [String: HostApproval] = [:]
  private var stderrTail: [String] = []
  private var requestCounter = 0

  /// Creates a session. The process does not launch until ``start()``.
  ///
  /// - Parameters:
  ///   - options: Launch flags for the process.
  ///   - permissionHandler: Answers the CLI's permission prompts. Without one the CLI never asks,
  ///     and tools outside the allow rules are denied.
  ///   - elicitationHandler: Answers MCP servers' questions. Without one every elicitation is declined.
  ///   - hostServers: MCP servers this process serves to the CLI itself.
  public init(options: SessionOptions, permissionHandler: PermissionHandler? = nil, elicitationHandler: ElicitationHandler? = nil, hostServers: [HostServer] = []) {
    (events, eventSink) = AsyncStream.makeStream(of: SessionEvent.self)
    self.options = options
    self.permissionHandler = permissionHandler
    self.elicitationHandler = elicitationHandler
    self.hostServers = hostServers
  }

  deinit {
    for host in hostTasks.values { host.task.cancel() }

    if let transport {
      transport.terminate()
      eventSink.yield(.exited(ProcessExit(code: nil, signal: nil, failure: "The session was deallocated.", stderr: stderrTail.joined(separator: "\n"))))
    }

    eventSink.finish()
  }

  /// Launches the CLI and runs the `initialize` handshake.
  ///
  /// A session runs one process; after it exits, create a new session with ``SessionOptions/resume`` to continue.
  ///
  /// - Returns: The slash commands, agents, models and account this CLI offers.
  /// - Throws: ``EngineError/alreadyStarted`` on a second call, ``EngineError/executableNotFound(searchPath:)``
  ///   when no installation was given and none is on the login shell's PATH, or the handshake's error.
  @discardableResult
  public func start() async throws -> InitializeInfo {
    guard !started else { throw EngineError.alreadyStarted }
    started = true
    let launch = Task { try await launch() }
    launching = launch

    try await withTaskCancellationHandler {
      try await launch.value
    } onCancel: {
      launch.cancel()
    }

    if isClosing {
      await close()
      throw EngineError.notRunning
    }

    let changes = commandChanges

    do {
      let info = try decode(InitializeInfo.self, from: try await request("initialize", options.initializeFields(hostServers: hostServers.map(\.name))), subtype: "initialize")
      initializeInfo = info

      if commandChanges == changes { commands = info.commands }

      return info
    } catch EngineError.notRunning where !isClosing {
      // The CLI's output ended before the handshake went out, so how it exited is the reason.
      await close()
      throw exitError ?? EngineError.notRunning
    } catch {
      transport?.terminate()
      throw error
    }
  }

  private func launch() async throws {
    defer { launching = nil }
    var installation = options.installation

    if installation == nil {
      do {
        installation = try await ClaudeInstallation.locate()
      } catch {
        let failure = isClosing ? EngineError.notRunning : error
        processExited(status: nil, error: failure)
        throw failure
      }
    }

    guard let installation, !isClosing else {
      processExited(status: nil, error: EngineError.notRunning)
      throw EngineError.notRunning
    }

    let launched = try await Transport.launch(
      executable: installation.executable,
      arguments: launchArguments,
      environment: options.environment(searchPath: installation.searchPath),
      workingDirectory: options.workingDirectory,
      onLine: { [weak self] line in await self?.receive(line) },
      onStderr: { [weak self] line in await self?.receiveStderr(line) },
      onExit: { [weak self] status, error in await self?.processExited(status: status, error: error) }
    )

    // A process that died at once can report its exit before this runs.
    if exit == nil { transport = launched }
  }

  /// Host tools that do not ask permission join the allowed tools, so the CLI runs them without a prompt.
  var launchArguments: [String] {
    var launch = options
    launch.allowedTools += hostServers.flatMap { server in server.tools.filter { !$0.asksPermission }.map { "mcp__\(server.name)__\($0.name)" } }
    return launch.arguments(permissionPrompts: permissionHandler != nil)
  }

  /// Queues a user message. Messages sent mid-turn run after the current turn.
  ///
  /// - Parameters:
  ///   - blocks: The message content: text, images and PDFs.
  ///   - uuid: The message's id. The CLI's echo of the message, with ``SessionOptions/replayUserMessages``, carries the same uuid.
  ///   - initiator: Who started the turn when it was not the user. The transcript records it as the turn's `turnOrigin`.
  /// - Returns: The message's uuid, for ``rewindFiles(to:dryRun:)`` and ``SessionOptions/resumeSessionAt``.
  /// - Throws: ``EngineError/notRunning`` before ``start()`` or after the process exits.
  @discardableResult
  public func send(_ blocks: [InputBlock], uuid: String = UUID().uuidString.lowercased(), initiator: TurnInitiator? = nil) throws -> String {
    guard let transport else { throw EngineError.notRunning }

    var frame: [String: JSONValue] = ["type": "user", "uuid": .string(uuid), "parent_tool_use_id": nil, "message": ["role": "user", "content": .array(blocks.map(\.json))]]
    if let initiator { frame["initiator"] = .string(initiator.rawValue) }
    try transport.send(.object(frame))
    return uuid
  }

  /// Queues a text message. See ``send(_:uuid:initiator:)-([InputBlock],_,_)``.
  @discardableResult
  public func send(_ text: String, uuid: String = UUID().uuidString.lowercased(), initiator: TurnInitiator? = nil) throws -> String {
    try send([.text(text)], uuid: uuid, initiator: initiator)
  }

  /// Stops the running turn.
  ///
  /// - Parameter cancelQueued: Also drops messages queued behind the turn.
  /// - Returns: Which queued messages will still run and which were cancelled.
  @discardableResult
  public func interrupt(cancelQueued: Bool = false) async throws -> InterruptReceipt {
    let fields: [String: JSONValue] = cancelQueued ? ["cancel_queued": true] : [:]
    return try decode(InterruptReceipt.self, from: try await request("interrupt", fields), subtype: "interrupt")
  }

  /// Takes a message queued behind the running turn back out of the CLI's queue.
  ///
  /// - Parameter uuid: The uuid the message was sent with.
  /// - Returns: False when the turn has already taken the message in.
  public func cancelQueued(_ uuid: String) async throws -> Bool {
    try await request("cancel_async_message", ["message_uuid": .string(uuid)])["cancelled"]?.bool == true
  }

  /// Switches the model for later requests.
  ///
  /// - Parameter model: An alias such as `opus` or a model id. Nil returns to the session's default model.
  public func setModel(_ model: String?) async throws {
    try await request("set_model", ["model": model.map(JSONValue.string) ?? .null])
  }

  /// Switches the permission mode. The CLI confirms with a ``Message/Kind/status(_:)`` frame.
  public func setPermissionMode(_ mode: PermissionMode) async throws {
    try await request("set_permission_mode", ["mode": .string(mode.rawValue)])
  }

  /// Caps thinking tokens per request.
  ///
  /// - Parameter tokens: The budget. Nil returns to the session's default budget.
  public func setMaxThinkingTokens(_ tokens: Int?) async throws {
    try await request("set_max_thinking_tokens", ["max_thinking_tokens": tokens.map { JSONValue.number(Double($0)) } ?? .null])
  }

  /// How full the context window is, by category.
  ///
  /// - Parameter summary: Skips the per-category token-count API calls.
  public func contextUsage(summary: Bool = false) async throws -> ContextUsage {
    try decode(ContextUsage.self, from: try await request("get_context_usage", ["detail": summary ? "summary" : "full"]), subtype: "get_context_usage")
  }

  /// Overlays settings for this session only, without writing a settings file.
  ///
  /// - Parameter settings: Settings keys and values, such as `fastMode`, `outputStyle` or `effortLevel`.
  public func applySettings(_ settings: [String: JSONValue]) async throws {
    try await request("apply_flag_settings", ["settings": .object(settings)])
  }

  /// Pauses prompt suggestions while no prompt is on screen. A new process starts unpaused.
  ///
  /// - Parameter paused: True stops suggestions; false resumes them.
  public func setPromptSuggestionsPaused(_ paused: Bool) async throws {
    _ = try await request("set_prompt_suggestions_paused", ["paused": .bool(paused)])
  }

  /// Turns fast mode on or off. A stream-json session starts with it off.
  public func setFastMode(_ enabled: Bool) async throws {
    try await applySettings(["fastMode": .bool(enabled)])
  }

  /// Switches the output style.
  ///
  /// - Parameter style: One of ``InitializeInfo/availableOutputStyles``.
  public func setOutputStyle(_ style: String) async throws {
    try await applySettings(["outputStyle": .string(style)])
  }

  /// Switches the reasoning effort.
  ///
  /// - Parameter level: `low`, `medium`, `high`, `xhigh` or `max`, as the model's ``InitializeInfo/Model/supportedEffortLevels`` allow.
  public func setEffort(_ level: String) async throws {
    try await applySettings(["effortLevel": .string(level)])
  }

  /// The merged settings in force (`effective`), their `sources`, and what the session `applied`.
  public func settings() async throws -> JSONValue {
    try await request("get_settings")
  }

  /// The model and effort the next request will use. The CLI reports them nowhere else before the first turn.
  public func appliedSettings() async throws -> AppliedSettings {
    let payload = try await request("get_settings")
    return try decode(AppliedSettings.self, from: payload["applied"] ?? [:], subtype: "get_settings")
  }

  /// Asks a small model for a short session title. The CLI saves nothing; ``rename(_:to:)`` does.
  ///
  /// - Parameter description: What to title, such as the first prompt.
  /// - Returns: The title, or nil when the model gave none.
  public func generateTitle(for description: String) async throws -> String? {
    try await request("generate_session_title", ["description": .string(description), "persist": false])["title"]?.string
  }

  /// Saves the session's name to its transcript as `custom-title`. The CLI echoes it as ``Message/Kind/titleChanged(_:)``.
  ///
  /// - Parameters:
  ///   - sessionId: The session to rename.
  ///   - title: The new name.
  public func rename(_ sessionId: String, to title: String) async throws {
    try await request("rename_session", ["title": .string(title), "source": "host", "session_id": .string(sessionId)])
  }

  /// Summarizes the conversation to free context. Progress arrives as `system/compact_boundary`.
  ///
  /// - Parameter instructions: What the summary should keep.
  /// - Returns: The uuid of the `/compact` message.
  @discardableResult
  public func compact(instructions: String? = nil) throws -> String {
    try send(["/compact", instructions].compactMap { $0 }.joined(separator: " "))
  }

  /// Turns an MCP server on or off for this session.
  public func setMcpServerEnabled(_ name: String, enabled: Bool) async throws {
    try await request("mcp_toggle", ["serverName": .string(name), "enabled": .bool(enabled)])
  }

  /// Reconnects an MCP server, such as one that failed or needs auth.
  public func reconnectMcpServer(_ name: String) async throws {
    try await request("mcp_reconnect", ["serverName": .string(name)])
  }

  /// Replaces the servers added through this call, leaving those from config files alone.
  ///
  /// - Parameter servers: MCP server configs by name, each such as `["type": "stdio", "command": "npx", "args": [...]]`.
  /// - Returns: The servers added and removed, and errors by server name.
  public func setMcpServers(_ servers: [String: JSONValue]) async throws -> McpSetServersResult {
    try decode(McpSetServersResult.self, from: try await request("mcp_set_servers", ["servers": .object(servers)]), subtype: "mcp_set_servers")
  }

  /// Reloads plugins, skills and their MCP servers from disk after installs or edits.
  @discardableResult
  public func reloadPlugins() async throws -> PluginReload {
    let changes = commandChanges
    let reload = try decode(PluginReload.self, from: try await request("reload_plugins"), subtype: "reload_plugins")

    if commandChanges == changes { commands = reload.commands }

    return reload
  }

  /// Live permission rules from every source, as `/permissions` lists them.
  public func permissionRules() async throws -> PermissionRules {
    let payload = try await request("list_permission_rules")
    return try decode(PermissionRules.self, from: payload["state"] ?? [:], subtype: "list_permission_rules")
  }

  /// Configured hooks and the catalog of hook events.
  public func hooks() async throws -> HooksListing {
    try decode(HooksListing.self, from: try await request("get_hooks_listing"), subtype: "get_hooks_listing")
  }

  /// Merges settings into a settings file, as the CLI's own settings writes do.
  ///
  /// - Parameters:
  ///   - settings: Keys and values to merge.
  ///   - file: The file to write.
  public func updateSettings(_ settings: [String: JSONValue], in file: SettingsFile) async throws {
    try await request("update_settings", ["source": .string(file.rawValue), "settings": .object(settings)])
  }

  /// Stops a background task: a backgrounded agent, Bash command, monitor or workflow.
  public func stopTask(_ taskId: String) async throws {
    try await request("stop_task", ["task_id": .string(taskId)])
  }

  /// The tail of a background task's output.
  public func taskOutput(_ taskId: String) async throws -> TaskOutput {
    try decode(TaskOutput.self, from: try await request("get_task_output", ["task_id": .string(taskId)]), subtype: "get_task_output")
  }

  /// Session totals and plan limits.
  public func usage() async throws -> PlanUsage {
    let payload = try await request("get_usage", ["skip_behaviors": true])
    var usage = try decode(PlanUsage.self, from: payload, subtype: "get_usage")
    usage.raw = payload
    return usage
  }

  /// Restores files changed by Edit and Write since a user message. Needs ``SessionOptions/enableFileCheckpointing``.
  ///
  /// - Parameters:
  ///   - userMessageId: A uuid ``send(_:uuid:initiator:)-([InputBlock],_,_)`` returned.
  ///   - dryRun: Reports the changes without making them.
  @discardableResult
  public func rewindFiles(to userMessageId: String, dryRun: Bool = false) async throws -> RewindResult {
    try decode(RewindResult.self, from: try await request("rewind_files", ["user_message_id": .string(userMessageId), "dry_run": .bool(dryRun)]), subtype: "rewind_files")
  }

  /// Every MCP server's connection status and tools.
  public func mcpStatus() async throws -> [McpServerStatus] {
    let payload = try await request("mcp_status")
    return try decode([McpServerStatus].self, from: payload["mcpServers"] ?? [], subtype: "mcp_status")
  }

  /// Sends any control request. Use it for subtypes this type does not wrap.
  ///
  /// - Parameters:
  ///   - subtype: The request's `subtype`, such as `get_settings`.
  ///   - fields: The request's other fields.
  ///   - timeout: How long to wait for the reply.
  /// - Returns: The success payload.
  /// - Throws: ``EngineError/controlError(subtype:message:code:)`` when the CLI answers with an error,
  ///   ``EngineError/timeout(subtype:)``, or ``EngineError/notRunning``.
  @discardableResult
  public func request(_ subtype: String, _ fields: [String: JSONValue] = [:], timeout: Duration = .seconds(60)) async throws -> JSONValue {
    guard let transport else { throw EngineError.notRunning }
    requestCounter += 1
    let requestId = "req_\(requestCounter)"
    var body = fields
    body["subtype"] = .string(subtype)
    let frame: JSONValue = ["type": "control_request", "request_id": .string(requestId), "request": .object(body)]

    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        guard !Task.isCancelled else { return continuation.resume(throwing: CancellationError()) }

        let timeoutTask = Task { [weak self] in
          do {
            try await Task.sleep(for: timeout)
          } catch {
            return
          }

          await self?.abandon(requestId, with: EngineError.timeout(subtype: subtype))
        }
        pending[requestId] = PendingRequest(subtype: subtype, continuation: continuation, timeout: timeoutTask)

        do {
          try transport.send(frame)
        } catch {
          fail(requestId, with: error)
        }
      }
    } onCancel: {
      Task { [weak self] in await self?.abandon(requestId, with: CancellationError()) }
    }
  }

  /// Gives up on a request the CLI may still answer.
  private func abandon(_ requestId: String, with error: any Error) {
    guard pending[requestId] != nil else { return }

    abandoned.insert(requestId)
    fail(requestId, with: error)
  }

  /// Closes stdin and waits for the CLI to exit. A ``start()`` still launching it stops and throws ``EngineError/notRunning``.
  ///
  /// - Parameter timeout: How long to wait before terminating the process.
  public func close(timeout: Duration = .seconds(10)) async {
    isClosing = true

    if let launching {
      launching.cancel()
      // `start()` reports a failed launch.
      _ = await launching.result
    }

    guard let transport else { return }
    transport.finishInput()

    let watchdog = Task {
      do {
        try await Task.sleep(for: timeout)
      } catch {
        return
      }

      transport.terminate()
    }

    await transport.waitForExit()
    watchdog.cancel()
  }

  // MARK: - Inbound

  private func receive(_ line: Data) {
    do {
      route(try JSONDecoder().decode(InboundFrame.self, from: line), line: line)
      return
    } catch {
      // A frame with a lone surrogate would otherwise be lost, leaving its tool call running or its control request unanswered.
      guard let repaired = JSONValue.repairingLoneSurrogates(line) else { return reject(line, error) }

      do {
        route(try JSONDecoder().decode(InboundFrame.self, from: repaired), line: repaired)
      } catch {
        reject(repaired, error)
      }
    }
  }

  private func route(_ frame: InboundFrame, line: Data) {
    switch frame {
    case .controlResponse(let frame): resolve(frame["response"] ?? .null, frame: line)
    case .controlRequest(let frame): handleControlRequest(frame, line: line)
    case .controlCancel(let requestId): withdraw(requestId)
    case .message(let message): deliver(message)
    }
  }

  /// Reports a line that did not decode. One that is JSON still reaches the host, as a message of unknown type.
  private func reject(_ line: Data, _ error: any Error) {
    if let cut = JSONValue.cuttingDeepValues(line) { return refuse(line, cut: cut) }

    let frame: JSONValue

    do {
      frame = try JSONValue(parsing: line)
    } catch {
      eventSink.yield(.protocolError("Invalid JSON: \(error)", frame: String(decoding: line, as: UTF8.self)))
      return
    }

    let type = frame["type"]?.string ?? ""
    eventSink.yield(.protocolError("Could not decode \(type): \(error)", frame: String(decoding: line, as: UTF8.self)))
    eventSink.yield(.message(Message(kind: .unknown(type: type), fields: frame)))
  }

  /// Reports a line nested too deep to read, and settles the control request it belongs to, which would otherwise wait for it.
  /// A message still reaches the host, without the values nested too deep.
  private func refuse(_ line: Data, cut: Data) {
    let error = JSONValue.TooDeep()

    do {
      let envelope = try JSONDecoder().decode(ControlEnvelope.self, from: cut)
      let replyId = envelope.type == "control_response" ? envelope.response?.requestId : nil

      if let replyId, abandoned.remove(replyId) != nil || answered.remove(replyId) != nil { return }

      eventSink.yield(.protocolError(error.localizedDescription, frame: String(decoding: line, as: UTF8.self)))

      if let replyId { fail(replyId, with: EngineError.invalidResponse(error.localizedDescription)) }

      if envelope.type == "control_request", let requestId = envelope.requestId { reply(to: requestId, error: error.localizedDescription) }

      if !["control_request", "control_response"].contains(envelope.type) { deliver(try JSONDecoder().decode(Message.self, from: cut)) }
    } catch {
      reject(cut, error)
    }
  }

  private func deliver(_ message: Message) {
    if case .systemInit(let info) = message.kind { systemInit = info }

    if case .system("session_state_changed") = message.kind, let changed = message.fields?["state"]?.string.flatMap(SessionState.init) {
      state = changed
      eventSink.yield(.stateChanged(changed))
    }

    if case .system("commands_changed") = message.kind, let listed = message.fields?["commands"] {
      do {
        commands = try listed.decode([SlashCommand].self)
        commandChanges += 1
      } catch {
        eventSink.yield(.protocolError("Could not decode commands_changed: \(error)", frame: ""))
      }
    }

    eventSink.yield(.message(message))
  }

  private func resolve(_ response: JSONValue, frame: Data) {
    guard let requestId = response["request_id"]?.string, let entry = pending.removeValue(forKey: requestId) else {
      let unknownId = response["request_id"]?.string ?? ""
      guard abandoned.remove(unknownId) == nil, answered.remove(unknownId) == nil else { return }

      eventSink.yield(.protocolError("control_response for an unknown request", frame: String(decoding: frame, as: UTF8.self)))
      return
    }

    entry.timeout.cancel()

    guard response["subtype"]?.string == "success" else {
      entry.continuation.resume(throwing: EngineError.controlError(subtype: entry.subtype, message: response["error"]?.string ?? "Unknown error", code: response["error_code"]?.string))
      return
    }

    entry.continuation.resume(returning: response["response"] ?? [:])
  }

  private func fail(_ requestId: String, with error: any Error) {
    guard let entry = pending.removeValue(forKey: requestId) else { return }
    entry.timeout.cancel()
    entry.continuation.resume(throwing: error)
  }

  private func handleControlRequest(_ frame: JSONValue, line: Data) {
    guard let requestId = frame["request_id"]?.string, let request = frame["request"] else {
      eventSink.yield(.protocolError("control_request without request_id", frame: String(decoding: line, as: UTF8.self)))
      return
    }

    let subtype = request["subtype"]?.string ?? ""

    switch subtype {
    case "can_use_tool" where permissionHandler != nil:
      guard let permissionHandler else { return }
      let permission: PermissionRequest

      do {
        permission = try PermissionRequest(requestId: requestId, request: request)
      } catch {
        reply(to: requestId, error: error.localizedDescription)
        eventSink.yield(.unhandledControlRequest(frame))
        return
      }

      let tool = hostTool(permission.toolName)

      do {
        try tool?.check?(permission.input)
      } catch {
        reply(to: requestId, with: Result { try PermissionDecision.deny(message: error.localizedDescription).json(for: permission) })
        return
      }

      pendingPermissionRequests[requestId] = permission
      permissionOrder.append(requestId)
      hostTasks[requestId] = HostTask(task: Task { [weak self] in
        let decision = await permissionHandler(permission)
        await self?.finishPermission(permission, with: decision, forHostTool: tool != nil)
      })
    case "elicitation":
      let elicitation = ElicitationRequest(requestId: requestId, request: request)

      guard let elicitationHandler else {
        reply(to: requestId, payload: ElicitationResponse.decline.json)
        eventSink.yield(.unhandledControlRequest(frame))
        return
      }

      hostTasks[requestId] = HostTask(task: Task { [weak self] in
        let response = await elicitationHandler(elicitation)
        await self?.finishHostRequest(requestId, with: .success(response.json))
      })
    case "mcp_message":
      guard let server = hostServers.first(where: { $0.name == request["server_name"]?.string }), let message = request["message"] else {
        reply(to: requestId, error: "Unknown host server: \(request["server_name"]?.string ?? "")")
        eventSink.yield(.unhandledControlRequest(frame))
        return
      }

      if message["method"]?.string == "notifications/cancelled" { cancelHostCall(message["params"]?["requestId"], on: server) }

      let wasAllowed = consumeApproval(for: message, on: server)
      let task = Task { [weak self] in
        let response = await server.answer(message, wasAllowed: wasAllowed)
        await self?.finishHostRequest(requestId, with: .success(["mcp_response": response]))
      }
      hostTasks[requestId] = HostTask(task: task, server: server.name, messageId: message["id"])
    case "request_user_dialog":
      // Sent only for dialog kinds the host declared, and this engine declares none; an answer would be discarded.
      eventSink.yield(.unhandledControlRequest(frame))
    default:
      reply(to: requestId, error: "Unsupported control request: \(subtype)")
      eventSink.yield(.unhandledControlRequest(frame))
    }
  }

  private func finishPermission(_ permission: PermissionRequest, with decision: PermissionDecision, forHostTool: Bool) {
    guard pendingPermissionRequests[permission.requestId] != nil else { return }

    let result = Result {
      let reply = try decision.json(for: permission)

      if forHostTool, case .allow(let updatedInput, _) = decision, let toolUseId = permission.toolUseId {
        allowedHostCalls[toolUseId] = HostApproval(requestId: permission.requestId, toolName: permission.toolName, input: try (updatedInput ?? permission.input).encoded())
      }

      return reply
    }
    finishHostRequest(permission.requestId, with: result)
  }

  /// Stops the handler of a call the CLI's MCP client gave up on. The call's control request is still answered once the handler returns.
  private func cancelHostCall(_ messageId: JSONValue?, on server: HostServer) {
    guard let messageId, let (requestId, host) = hostTasks.first(where: { $0.value.server == server.name && $0.value.messageId == messageId }), !host.task.isCancelled else { return }

    host.task.cancel()
    eventSink.yield(.requestWithdrawn(requestId: requestId))
  }

  private func consumeApproval(for message: JSONValue, on server: HostServer) -> Bool {
    guard message["method"]?.string == "tools/call", message["id"] != nil, let params = message["params"],
          let toolUseId = params["_meta"]?["claudecode/toolUseId"]?.string, let name = params["name"]?.string,
          let approval = allowedHostCalls.removeValue(forKey: toolUseId) else { return false }

    do {
      return try approval.toolName == "mcp__\(server.name)__\(name)" && approval.input == (params["arguments"] ?? [:]).encoded()
    } catch {
      log.error("Arguments of \(name, privacy: .public) not compared with the approved ones: \(error.localizedDescription, privacy: .public)")
      return false
    }
  }

  /// The host tool a permission request is for, by its `mcp__<server>__<tool>` name.
  private func hostTool(_ name: String) -> HostTool? {
    for server in hostServers {
      if let tool = server.tools.first(where: { "mcp__\(server.name)__\($0.name)" == name }) { return tool }
    }

    return nil
  }

  private func finishHostRequest(_ requestId: String, with result: Result<JSONValue, any Error>) {
    guard hostTasks.removeValue(forKey: requestId) != nil else { return }
    forgetPermission(requestId)
    reply(to: requestId, with: result)
  }

  private func reply(to requestId: String, with result: Result<JSONValue, any Error>) {
    switch result {
    case .success(let payload): reply(to: requestId, payload: payload)
    case .failure(let error): reply(to: requestId, error: error.localizedDescription)
    }
  }

  private func withdraw(_ requestId: String?) {
    guard let requestId else { return }

    allowedHostCalls = allowedHostCalls.filter { $0.value.requestId != requestId }
    guard let host = hostTasks.removeValue(forKey: requestId) else { return }

    forgetPermission(requestId)
    // `cancelHostCall` already reported a cancelled one.
    guard !host.task.isCancelled else { return }

    host.task.cancel()
    eventSink.yield(.requestWithdrawn(requestId: requestId))
  }

  private func forgetPermission(_ requestId: String) {
    pendingPermissionRequests[requestId] = nil
    permissionOrder.removeAll { $0 == requestId }
  }

  private func reply(to requestId: String, payload: JSONValue) {
    answered.insert(requestId)
    write(["type": "control_response", "response": ["subtype": "success", "request_id": .string(requestId), "response": payload]])
  }

  private func reply(to requestId: String, error: String) {
    answered.insert(requestId)
    write(["type": "control_response", "response": ["subtype": "error", "request_id": .string(requestId), "error": .string(error)]])
  }

  private func write(_ frame: JSONValue) {
    do {
      try transport?.send(frame)
    } catch {
      eventSink.yield(.protocolError("Could not send reply: \(error)", frame: ""))
    }
  }

  private func receiveStderr(_ line: String) {
    stderrTail.append(line)
    if stderrTail.count > 40 { stderrTail.removeFirst() }
    eventSink.yield(.stderr(line))
  }

  private func processExited(status: TerminationStatus?, error: (any Error)?) {
    transport = nil
    let stderr = stderrTail.joined(separator: "\n")
    var processExit = ProcessExit(code: nil, signal: nil, failure: error.map { "\($0)" }, stderr: stderr)

    switch status {
    case .exited(let code): processExit = ProcessExit(code: code, signal: nil, failure: nil, stderr: stderr)
    case .signaled(let signal): processExit = ProcessExit(code: nil, signal: signal, failure: nil, stderr: stderr)
    case nil: break
    }

    exit = processExit
    let failure = EngineError.processExited(code: processExit.code ?? processExit.signal ?? -1, signaled: processExit.signal != nil, stderr: processExit.failure ?? stderr)
    exitError = failure

    for entry in pending.values {
      entry.timeout.cancel()
      entry.continuation.resume(throwing: failure)
    }

    pending.removeAll()

    for host in hostTasks.values { host.task.cancel() }

    hostTasks.removeAll()
    allowedHostCalls.removeAll()
    pendingPermissionRequests.removeAll()
    permissionOrder.removeAll()

    if state != .idle {
      state = .idle
      eventSink.yield(.stateChanged(.idle))
    }

    eventSink.yield(.exited(processExit))
    eventSink.finish()
  }

  private func decode<Model: Decodable>(_ type: Model.Type, from payload: JSONValue, subtype: String) throws -> Model {
    do {
      return try payload.decode(type)
    } catch {
      throw EngineError.invalidResponse("\(subtype): \(error)")
    }
  }
}

/// The ids of a control frame whose contents cannot be read.
private struct ControlEnvelope: Decodable {
  struct Response: Decodable {
    let requestId: String?

    private enum CodingKeys: String, CodingKey {
      case requestId = "request_id"
    }
  }

  let type: String?
  let requestId: String?
  let response: Response?

  private enum CodingKeys: String, CodingKey {
    case type, response
    case requestId = "request_id"
  }
}

/// A line from the CLI, decoded in one pass: a control frame, kept as JSON for its handler, or a message.
private enum InboundFrame: Decodable {
  case controlResponse(JSONValue)
  case controlRequest(JSONValue)
  case controlCancel(requestId: String?)
  case message(Message)

  private enum CodingKeys: String, CodingKey {
    case type
    case requestId = "request_id"
  }

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)

    switch try container.decodeIfPresent(String.self, forKey: .type) {
    case "control_response": self = .controlResponse(try JSONValue(from: decoder))
    case "control_request": self = .controlRequest(try JSONValue(from: decoder))
    case "control_cancel_request": self = .controlCancel(requestId: try container.decodeIfPresent(String.self, forKey: .requestId))
    default: self = .message(try Message(from: decoder))
    }
  }
}
