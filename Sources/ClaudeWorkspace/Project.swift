import Foundation

/// A working directory with Claude sessions. Sessions run in its `.claude/worktrees/` belong to it too.
@MainActor @Observable
public final class Project: Identifiable {
  public let path: URL
  /// Newest first.
  public internal(set) var sessions: [Session] = []

  public nonisolated var id: URL { path }
  public var name: String { path.lastPathComponent }
  /// Sessions no other session started.
  public var rootSessions: [Session] { sessions.filter { $0.parent == nil } }

  init(path: URL) {
    self.path = path
  }
}
