import ClaudeEngine
import Foundation

/// What was picked for a session. A nil field leaves the CLI's default in force.
public struct SessionSettings: Codable, Sendable, Hashable {
  /// A `value` from `InitializeInfo.models`, such as `opus`.
  public var model: String?
  /// low, medium, high, xhigh or max.
  public var effort: String?
  public var permissionMode: PermissionMode?
  public var fastMode: Bool?

  public init(model: String? = nil, effort: String? = nil, permissionMode: PermissionMode? = nil, fastMode: Bool? = nil) {
    self.model = model
    self.effort = effort
    self.permissionMode = permissionMode
    self.fastMode = fastMode
  }
}

/// Another process that has a session open, such as `claude` in a terminal or the Claude app, from the CLI's `sessions/<pid>.json`.
public struct SessionOwner: Sendable, Equatable {
  public var pid: Int32
  /// `idle`, `busy`, or `waiting` while it asks its user something.
  public var status: String
  /// How the process was started: `cli`, `claude-desktop` and others.
  public var entrypoint: String?

  public var isBusy: Bool { status != "idle" }
}

/// The subagent a session is: the Agent call that started it, from the agent's `agent-<id>.meta.json`.
public struct SessionAgent: Sendable, Equatable {
  public let toolUseId: String
  /// The agent's type, such as `Explore`.
  public let type: String?
  /// The CLI marks an agent finished once it has reported back, or waits on its own background work.
  public let isFinished: Bool
}

/// When a session's history was read: the transcript's date and size, and whether the last turn was left open.
struct HistoryStamp: Equatable {
  var modified: Date?
  var size: Int?
  var leavesTurnOpen: Bool
  var isOwned: Bool
}

/// One Claude conversation, on disk as `<id>.jsonl`, whether or not a process is attached to it. A subagent is a session too, under
/// the session that started it, on disk as `<session id>/subagents/agent-<id>.jsonl`; its transcript comes from its parent's.
@MainActor @Observable
public final class Session: Identifiable {
  public let id: String
  @ObservationIgnored public internal(set) weak var project: Project?
  /// `<id>.jsonl`, once the CLI has written it.
  public internal(set) var transcriptFile: URL?
  /// History from `Workspace.loadHistory`, then whatever the live process adds.
  public internal(set) var transcript = Transcript() {
    didSet {
      transcriptRevision &+= 1

      for child in children where child.historyLoad != nil {
        if let agent = child.agent { child.transcript = transcript.agentTranscript(agent.toolUseId) ?? Transcript() }
      }
    }
  }
  @ObservationIgnored public private(set) var transcriptRevision = 0
  /// The directory the CLI ran in: the project, or one of its worktrees.
  public internal(set) var workingDirectory: URL
  /// The worktree name when the session ran in `<project>/.claude/worktrees/<name>`.
  public internal(set) var worktree: String?
  public internal(set) var gitBranch: String?
  public internal(set) var createdAt: Date?
  public internal(set) var updatedAt: Date
  /// The title the CLI saved, from `/rename` or its own naming.
  public internal(set) var customTitle: String?
  public internal(set) var lastPrompt: String?
  /// The last turn's `wrap_up` recap, else its last reply. Nil before any reply.
  public internal(set) var closing: String?
  /// The title set through `Workspace.rename`, which wins over the CLI's.
  public internal(set) var appTitle: String?
  public internal(set) var isArchived = false
  /// Kept at the top of a session list.
  public internal(set) var isPinned = false
  /// The model, effort, permission mode and fast mode picked through `LiveSession`, and the mode the CLI itself moved to.
  public internal(set) var settings = SessionSettings()
  /// The session that started this one as a subsession.
  @ObservationIgnored public internal(set) weak var parent: Session?
  /// In no particular order.
  public internal(set) var children: [Session] = []
  /// Set for a subagent, whose parent is the session or agent that started it.
  public internal(set) var agent: SessionAgent?
  /// The attached process, from `Workspace.start` or `Workspace.open`. It stays after the process exits so its exit status and task list stay readable.
  public internal(set) var live: LiveSession?
  /// The other process that has this session open. Nil while it runs here or nowhere.
  public internal(set) var owner: SessionOwner?
  /// When this app last showed the session, from `Workspace.markRead`.
  public internal(set) var readAt: Date?
  /// When a turn last ended in a process this app ran.
  public internal(set) var turnEndedAt: Date?
  /// The desktop app's view of the session, from `Workspace.readDesktop`. Nil for a session it does not have.
  public internal(set) var desktop: DesktopMarks?
  /// The read of the transcript from disk, in flight or done. A session started here has nothing to read.
  @ObservationIgnored var historyLoad: Task<Void, any Error>?
  @ObservationIgnored var opening: Task<LiveSession, any Error>?
  @ObservationIgnored var historyReader: TranscriptHistoryReader?
  @ObservationIgnored var historyGeneration = 0
  @ObservationIgnored var releasesHistory = false
  /// The transcript as it was when its summary was last read, for a session another process has open whose history is not read here.
  @ObservationIgnored var summaryStamp: HistoryStamp?
  var unloadedHistory: (firstPrompt: String?, lastStatus: Turn.Status?, lastStartedAt: Date?)?

  public var firstPrompt: String? { unloadedHistory?.firstPrompt ?? transcript.turns.lazy.compactMap { $0.prompt?.text }.first }
  public var lastTurnStatus: Turn.Status? { transcript.turns.last?.status ?? unloadedHistory?.lastStatus }
  public var lastTurnStartedAt: Date? { transcript.turns.last?.startedAt ?? unloadedHistory?.lastStartedAt }

  public var title: String? { appTitle ?? customTitle ?? lastPrompt }

  /// The session whose process runs a subagent, at the top of its agents; the session itself for one that is not a subagent.
  public var agentRoot: Session? {
    var root: Session? = self

    while let session = root, session.agent != nil { root = session.parent }

    return root
  }

  /// A subagent's task in its root session's transcript, which holds every agent's, while that transcript is read.
  public var agentTask: ClaudeTask? { agent.flatMap { agentRoot?.transcript.task($0.toolUseId) } }

  /// A subagent is running while its task is active, or, with its root session's transcript unread, until the CLI marks it finished
  /// while a process has that session open.
  public var isAgentRunning: Bool {
    guard let agent else { return false }

    if let task = agentTask { return task.status.isActive }

    return !agent.isFinished && (agentRoot?.live?.isRunning == true || agentRoot?.owner != nil)
  }

  /// A turn ended, here or in the desktop app, after the session was last shown in either. Subagents are never unread.
  public var isUnread: Bool {
    guard agent == nil, let ended = [turnEndedAt, desktop?.turnEndedAt].compactMap(\.self).max() else { return false }

    guard let seen = [readAt, desktop?.seenUntil].compactMap(\.self).max() else { return true }

    return ended > seen
  }

  init(id: String, workingDirectory: URL, updatedAt: Date) {
    self.id = id
    self.workingDirectory = workingDirectory
    self.updatedAt = updatedAt
  }
}
