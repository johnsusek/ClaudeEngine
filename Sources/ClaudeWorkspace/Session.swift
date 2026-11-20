import Foundation

/// One Claude conversation, on disk as `<id>.jsonl`, whether or not a process is attached to it.
@MainActor @Observable
public final class Session: Identifiable {
  public let id: String
  @ObservationIgnored public internal(set) weak var project: Project?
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
  /// The session that started this one as a subsession.
  @ObservationIgnored public internal(set) weak var parent: Session?
  public internal(set) var children: [Session] = []
  /// The attached process, from `Workspace.start` or `Workspace.open`. It stays after the process exits so its transcript remains readable.
  public internal(set) var live: LiveSession?

  public var title: String? { appTitle ?? customTitle ?? lastPrompt }

  init(id: String, workingDirectory: URL, updatedAt: Date) {
    self.id = id
    self.workingDirectory = workingDirectory
    self.updatedAt = updatedAt
  }
}
