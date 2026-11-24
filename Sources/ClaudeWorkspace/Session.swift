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

/// When a session's history was read: the transcript's date and size, and whether the last turn was left open.
struct HistoryStamp: Equatable {
  var modified: Date?
  var size: Int?
  var leavesTurnOpen: Bool
}

/// One Claude conversation, on disk as `<id>.jsonl`, whether or not a process is attached to it.
@MainActor @Observable
public final class Session: Identifiable {
  public let id: String
  @ObservationIgnored public internal(set) weak var project: Project?
  /// `<id>.jsonl`, once the CLI has written it.
  public internal(set) var transcriptFile: URL?
  /// History from `Workspace.loadHistory`, then whatever the live process adds.
  public internal(set) var transcript = Transcript()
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
  /// The title set through `Workspace.rename`, which wins over the CLI's.
  public internal(set) var appTitle: String?
  public internal(set) var isArchived = false
  /// Kept at the top of a session list.
  public internal(set) var isPinned = false
  /// The model, effort, permission mode and fast mode picked through `LiveSession`, and the mode the CLI itself moved to.
  public internal(set) var settings = SessionSettings()
  /// The session that started this one as a subsession.
  @ObservationIgnored public internal(set) weak var parent: Session?
  public internal(set) var children: [Session] = []
  /// The attached process, from `Workspace.start` or `Workspace.open`. It stays after the process exits so its exit status and task list stay readable.
  public internal(set) var live: LiveSession?
  /// The other process that has this session open. Nil while it runs here or nowhere.
  public internal(set) var owner: SessionOwner?
  /// The read of the transcript from disk, in flight or done. A session started here has nothing to read.
  @ObservationIgnored var historyLoad: Task<Void, any Error>?
  @ObservationIgnored var historyStamp: HistoryStamp?

  public var title: String? { appTitle ?? customTitle ?? lastPrompt }

  init(id: String, workingDirectory: URL, updatedAt: Date) {
    self.id = id
    self.workingDirectory = workingDirectory
    self.updatedAt = updatedAt
  }
}
