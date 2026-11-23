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
  public private(set) var streaming = StreamingMessage()
  public private(set) var initializeInfo: InitializeInfo?
  /// The CLI's own line on what it is doing now, from `system/task_summary`. Nil between turns, and for a host the CLI sends no summaries.
  public private(set) var activity: String?
  /// Permission prompts waiting on `respond`, oldest first.
  public private(set) var pendingPermissions: [PermissionRequest] = []
  /// Protocol errors and requests the engine could not serve.
  public private(set) var issues: [String] = []
  public private(set) var exit: ProcessExit?

  public var isRunning: Bool { exit == nil }

  @ObservationIgnored private var answers: [String: CheckedContinuation<PermissionDecision, Never>] = [:]
  @ObservationIgnored private var eventLoop: Task<Void, Never>?

  init(options: SessionOptions, session: Session) {
    self.session = session
    // A resumed session's history already holds its task calls.
    taskList = TaskList(session.transcript)
    let owner = Owner()
    engine = ClaudeSession(options: options) { request in
      guard let live = await owner.live else { return .deny(message: "The session closed.") }
      return await live.ask(request)
    }
    owner.live = self
    eventLoop = Task { [weak self, events = engine.events] in
      for await event in events { self?.handle(event) }
    }
  }

  func start() async throws {
    initializeInfo = try await engine.start()
  }

  @discardableResult
  public func send(_ text: String) async throws -> String {
    try await engine.send(text)
  }

  @discardableResult
  public func send(_ blocks: [InputBlock]) async throws -> String {
    try await engine.send(blocks)
  }

  public func interrupt() async throws {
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

  private func handle(_ event: SessionEvent) {
    switch event {
    case .message(let message):
      // Both reducers change in one main-actor step, so an observer never sees a block in both or in neither.
      if case .streamEvent = message.kind {
        streaming.apply(message)
        return
      }

      session?.transcript.apply(message)
      taskList.apply(message)
      streaming.apply(message)

      switch message.kind {
      case .taskSummary(let detail): activity = detail
      case .result where message.raw["parent_tool_use_id"]?.string == nil: activity = nil
      default: break
      }
    case .stateChanged(let state):
      self.state = state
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
      // No result frame is coming for a turn the process left open.
      session?.transcript.endTurn()
      for requestId in Array(answers.keys) { withdraw(requestId) }
    }
  }
}

/// Lets the permission handler reach its `LiveSession`, which does not exist yet when the engine session is made.
@MainActor
private final class Owner {
  weak var live: LiveSession?
}
