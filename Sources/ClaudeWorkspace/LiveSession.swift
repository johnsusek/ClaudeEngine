import ClaudeEngine
import Foundation

/// A running `claude` process for a session. Messages go to the session's `transcript`; the rest is state a UI can bind to.
@MainActor @Observable
public final class LiveSession {
  public let engine: ClaudeSession
  @ObservationIgnored public private(set) weak var session: Session?
  public private(set) var state = SessionState.idle
  public private(set) var taskList = TaskList()
  /// The reply being written. Its blocks follow the session's `transcript` with no overlap.
  private var streamingRevision = 0
  /// The current stream without observing deltas, for callers with a separate stream display.
  @ObservationIgnored public private(set) var streamingSnapshot = StreamingMessage()
  public var streaming: StreamingMessage {
    _ = streamingRevision
    return streamingSnapshot
  }
  public private(set) var initializeInfo: InitializeInfo?
  /// The CLI's own line on what it is doing now, from `system/task_summary`. Nil between turns, and for a host the CLI sends no summaries.
  public private(set) var activity: String?
  /// The CLI's guess at the next prompt, from `prompt_suggestion`. Nil from the start of the next turn.
  public private(set) var promptSuggestion: String?
  /// The model the next request will use, as the CLI resolves it, such as `claude-opus-5-5`.
  public private(set) var model: String?
  /// low, medium, high, xhigh or max. Nil for a model without effort levels.
  public private(set) var effort: String?
  /// Follows the CLI, which changes the mode itself when a plan is approved or an answer allows edits for the session.
  public private(set) var permissionMode: PermissionMode?
  /// Whether the session asks for fast output. The CLI honors it when the model and the account allow.
  public private(set) var fastMode = false
  /// How full the context window is. Read once the process is up, after every turn's result and after a change of model, which changes the window.
  public private(set) var contextUsage: ContextUsage?
  /// Permission prompts waiting on `respond`, oldest first.
  public private(set) var pendingPermissions: [PermissionRequest] = []
  /// Protocol errors and requests the engine could not serve.
  public private(set) var issues: [String] = []
  public private(set) var exit: ProcessExit?

  public var isRunning: Bool { exit == nil }

  /// The entry of `initializeInfo.models` in force: the one picked through `setModel` when it resolves to `model`, else the first that does.
  public var modelInfo: InitializeInfo.Model? {
    let matches = (initializeInfo?.models ?? []).filter { ($0.resolvedModel ?? $0.value) == model }
    return matches.first { $0.value == session?.settings.model } ?? matches.first
  }

  @ObservationIgnored private var answers: [String: CheckedContinuation<PermissionDecision, Never>] = [:]
  @ObservationIgnored private var eventLoop: Task<Void, Never>?
  /// Writes the session's settings and turn end to the workspace's records.
  @ObservationIgnored private let saveRecord: @MainActor (Session) throws -> Void
  @ObservationIgnored var onExit: @MainActor (Session) -> Void = { _ in }
  /// Takes the account's plan usage, which every session shares.
  @ObservationIgnored private let onPlanUsage: @MainActor (PlanUsage) -> Void
  /// Counts `get_settings` reads, so a reply that a newer read has overtaken is dropped.
  @ObservationIgnored private var appliedReads = 0
  @ObservationIgnored private var usageReads = 0
  /// Set once the first prompt went out for a title, so a second send before the title arrives asks for none.
  @ObservationIgnored private var titleRequested = false

  /// Takes the task list from the history, for a fork whose history is read after its process started.
  func seedTasks() { taskList = TaskList(session?.transcript ?? Transcript()) }

  init(options: SessionOptions, session: Session, hostServers: [HostServer], onPlanUsage: @escaping @MainActor (PlanUsage) -> Void, saveRecord: @escaping @MainActor (Session) throws -> Void) {
    self.session = session
    self.onPlanUsage = onPlanUsage
    self.saveRecord = saveRecord
    // A resumed session's history already holds its task calls.
    taskList = TaskList(session.transcript)
    let owner = Owner()
    engine = ClaudeSession(options: options, permissionHandler: { request in
      guard let live = await owner.live else { return .deny(message: "The session closed.") }
      return await live.ask(request)
    }, hostServers: hostServers)
    owner.live = self
    eventLoop = Task { [weak self, events = engine.events] in
      for await event in events { self?.handle(event) }
    }
  }

  func start() async throws {
    let info = try await engine.start()
    initializeInfo = info
    permissionMode = info.currentPermissionMode
    fastMode = (info.fastModeState ?? "off") != "off"

    // The CLI has no launch flag for fast mode, so a session that had it on gets it back here.
    if session?.settings.fastMode == true, !fastMode {
      do {
        try await engine.setFastMode(true)
        fastMode = true
      } catch {
        issues.append("Could not turn fast mode back on: \(error.localizedDescription)")
      }
    }

    await readApplied()
    Task { await readContextUsage() }
    Task { await readPlanUsage() }
  }

  /// `value` is one of `initializeInfo.models`. It applies from the next request, also mid-turn.
  public func setModel(_ value: String) async throws {
    try await engine.setModel(value)
    await readApplied()
    await readContextUsage()
    try record { $0.model = value }
  }

  /// A level from `modelInfo.supportedEffortLevels`.
  public func setEffort(_ level: String) async throws {
    try await engine.setEffort(level)
    await readApplied()
    try record { $0.effort = level }
  }

  /// The CLI refuses `bypassPermissions` unless it was launched with `--dangerously-skip-permissions`.
  public func setPermissionMode(_ mode: PermissionMode) async throws {
    try await engine.setPermissionMode(mode)
    permissionMode = mode
    try record { $0.permissionMode = mode }
  }

  public func setFastMode(_ enabled: Bool) async throws {
    try await engine.setFastMode(enabled)
    fastMode = enabled
    try record { $0.fastMode = enabled }
  }

  /// Changes the session's saved settings, which the next launch of this conversation starts with.
  private func record(_ change: (inout SessionSettings) -> Void) throws {
    guard let session else { return }

    change(&session.settings)
    try saveRecord(session)
  }

  @discardableResult
  public func send(_ text: String, uuid: String = UUID().uuidString.lowercased()) async throws -> String {
    try await send([.text(text)], uuid: uuid)
  }

  /// The CLI's echo of the message carries `uuid`.
  @discardableResult
  public func send(_ blocks: [InputBlock], uuid: String = UUID().uuidString.lowercased()) async throws -> String {
    let sent = try await engine.send(blocks, uuid: uuid)
    let texts = blocks.compactMap { block in
      guard case .text(let text) = block else { return nil as String? }
      return text
    }

    let prompt = texts.joined(separator: "\n\n")
    requestTitle(for: prompt)
    // An image-only prompt has no text; an empty `lastPrompt` would read as a title and block the automatic one.
    if !prompt.isEmpty { session?.lastPrompt = prompt }
    return sent
  }

  /// Names a session that has no title from its first prompt, the way the desktop app does. The CLI's echo of the rename sets `customTitle`.
  private func requestTitle(for prompt: String) {
    guard let session, session.title == nil, !titleRequested, !prompt.isEmpty else { return }

    titleRequested = true
    Task {
      do {
        guard let title = try await engine.generateTitle(for: prompt) else { return }

        try await engine.rename(session.id, to: title)
      } catch {
        if isRunning { issues.append("Could not title the session: \(error.localizedDescription)") }
      }
    }
  }

  public func interrupt() async throws {
    session?.transcript.interruptTurn()
    try await engine.interrupt()
  }

  /// Answers a prompt from `pendingPermissions`.
  public func respond(to request: PermissionRequest, with decision: PermissionDecision) {
    answers.removeValue(forKey: request.requestId)?.resume(returning: decision)
    pendingPermissions.removeAll { $0.requestId == request.requestId }
  }

  public func close() async {
    await engine.close()
  }

  private func ask(_ request: PermissionRequest) async -> PermissionDecision {
    await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        answers[request.requestId] = continuation
        pendingPermissions.append(request)
      }
    } onCancel: {
      Task { @MainActor in self.withdraw(request.requestId) }
    }
  }

  /// The CLI withdrew the prompt; the engine sends no reply, so any decision unblocks the handler.
  private func withdraw(_ requestId: String) {
    answers.removeValue(forKey: requestId)?.resume(returning: .deny(message: "Withdrawn."))
    pendingPermissions.removeAll { $0.requestId == requestId }
  }

  /// Reads the model and effort in force. `initialize` reports neither, and a change of model can change the effort.
  private func readApplied() async {
    appliedReads += 1
    let read = appliedReads

    do {
      let applied = try await engine.appliedSettings()
      guard read == appliedReads else { return }

      model = applied.model
      effort = applied.effort
    } catch {
      if isRunning { issues.append("Could not read the session's model and effort: \(error.localizedDescription)") }
    }
  }

  /// Reads the plan limits, which the workspace keeps. Done at start and after every turn's result.
  public func readPlanUsage() async {
    do {
      onPlanUsage(try await engine.usage())
    } catch {
      if isRunning { issues.append("Could not read the plan usage: \(error.localizedDescription)") }
    }
  }

  private func readContextUsage() async {
    usageReads += 1
    let read = usageReads

    do {
      let usage = try await engine.contextUsage(summary: true)
      if read == usageReads { contextUsage = usage }
    } catch {
      if isRunning { issues.append("Could not read the context usage: \(error.localizedDescription)") }
    }
  }

  /// Takes a permission mode the CLI reports, which is also the mode a resumed session should come back in.
  private func follow(_ mode: PermissionMode) {
    guard mode != permissionMode else { return }

    permissionMode = mode

    do {
      try record { $0.permissionMode = mode }
    } catch {
      issues.append("Could not save the session's permission mode: \(error.localizedDescription)")
    }
  }

  private func handle(_ event: SessionEvent) {
    switch event {
    case .message(let message):
      // Both reducers change in one main-actor step, so an observer never sees a block in both or in neither.
      if case .streamEvent(let stream) = message.kind {
        // The task summary describes the last tool call, so it is out of date once the answer starts.
        if stream.parentToolUseId == nil, case .contentBlockStart(_, .text) = stream.event { activity = nil }
        applyStreaming(message)
        return
      }

      session?.transcript.apply(message)
      taskList.apply(message)
      applyStreaming(message)

      // The transcript file changes with every frame, but only a rescan reads its date, so a long turn would keep its start date.
      // Moving it twice a minute keeps lists sorted by activity without re-sorting them on every frame.
      if let session, Date.now.timeIntervalSince(session.updatedAt) > 30 { session.updatedAt = .now }

      switch message.kind {
      case .taskSummary(let detail):
        activity = detail
      case .assistant(let assistant) where assistant.parentToolUseId == nil && assistant.message.content.contains(where: { if case .text = $0 { true } else { false } }):
        activity = nil
      case .status(let status):
        if let mode = status.permissionMode { follow(mode) }
      case .titleChanged(let title):
        session?.customTitle = title.isEmpty ? nil : title
      case .promptSuggestion(let text):
        promptSuggestion = text.isEmpty ? nil : text
      case .systemInit(let info):
        model = info.model
        follow(info.permissionMode)
      case .result where message.raw["parent_tool_use_id"]?.string == nil:
        activity = nil

        if let session {
          session.turnEndedAt = .now

          if let turn = session.transcript.turns.last {
            let replies = session.transcript.messages[turn.messageRange].reversed().lazy.compactMap { message -> [ContentBlock]? in
              guard case .assistant(let assistant) = message.kind, assistant.parentToolUseId == nil else { return nil }

              return assistant.message.content
            }
            session.closing = TranscriptSummary.closing(of: replies) ?? session.closing
          }

          do {
            try saveRecord(session)
          } catch {
            issues.append("Could not save when the turn ended: \(error.localizedDescription)")
          }
        }

        // A slash command or a fallback can change the model and effort during a turn.
        Task {
          await readApplied()
          await readContextUsage()
        }
        Task { await readPlanUsage() }
      default:
        break
      }
    case .stateChanged(let state):
      self.state = state
      if state == .running { promptSuggestion = nil }
    case .requestWithdrawn(let requestId):
      withdraw(requestId)
    case .unhandledControlRequest(let request):
      issues.append("Unhandled control request: \(request["subtype"]?.string ?? "unknown")")
    case .protocolError(let message, _):
      issues.append(message)
    case .stderr:
      break
    case .exited(let exit):
      self.exit = exit
      state = .idle
      activity = nil
      // No result frame is coming for a turn the process left open, and no task frame for the agents it was running.
      session?.transcript.endTurn()
      session?.transcript.stopActiveTasks()
      for requestId in Array(answers.keys) { withdraw(requestId) }
      if let session { onExit(session) }
    }
  }

  private func applyStreaming(_ message: Message) {
    let previousId = streamingSnapshot.messageId
    let changed = streamingSnapshot.apply(message)

    if changed || previousId != streamingSnapshot.messageId { streamingRevision &+= 1 }
  }
}

/// Lets the permission handler reach its `LiveSession`, which does not exist yet when the engine session is made.
@MainActor
private final class Owner {
  weak var live: LiveSession?
}
