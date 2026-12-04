import Foundation

/// A working directory with Claude sessions. Sessions run in its `.claude/worktrees/` belong to it too.
@MainActor @Observable
public final class Project: Identifiable {
  public let path: URL
  /// In no particular order.
  public internal(set) var sessions: [Session] = []

  /// Collects the sessions run in throwaway `scratch-<date>-<hex>` folders; see `Workspace.scratchDirectory`.
  public let isScratch: Bool

  public nonisolated var id: URL { path }
  public var name: String { isScratch ? "Scratch" : path.lastPathComponent }
  /// Sessions no other session in this project started.
  public var rootSessions: [Session] { sessions.filter { $0.parent?.project !== self } }

  init(path: URL, isScratch: Bool = false) {
    self.path = path
    self.isScratch = isScratch
  }
}
