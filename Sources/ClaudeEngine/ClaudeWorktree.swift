import Foundation
import Subprocess
import System

/// A git worktree that `claude --worktree` created under `<repo>/.claude/worktrees/`.
public struct ClaudeWorktree: Sendable, Hashable {
  public let path: URL
  public let name: String
  public let branch: String?
  public let head: String
  /// Claude locks a worktree with its session pid. The lock outlives the process.
  public let lockReason: String?

  /// True while the process named in the lock is still running.
  public var isInUse: Bool {
    guard let lockReason, let range = lockReason.range(of: #"pid (\d+)"#, options: .regularExpression), let pid = Int32(lockReason[range].dropFirst(4)) else { return false }
    return kill(pid, 0) == 0
  }

  public static func list(in repository: URL) async throws -> [ClaudeWorktree] {
    let output = try await git(["worktree", "list", "--porcelain"], in: repository)

    return output.components(separatedBy: "\n\n").compactMap { record in
      var fields: [String: String] = [:]

      for line in record.split(separator: "\n") {
        let parts = line.split(separator: " ", maxSplits: 1)
        fields[String(parts[0])] = parts.count > 1 ? String(parts[1]) : ""
      }

      guard let path = fields["worktree"], path.contains("/.claude/worktrees/") else { return nil }
      let url = URL(filePath: path)
      return ClaudeWorktree(path: url, name: url.lastPathComponent, branch: fields["branch"]?.replacingOccurrences(of: "refs/heads/", with: ""), head: fields["HEAD"] ?? "", lockReason: fields["locked"])
    }
  }

  /// Removes the worktree, even when locked or dirty, and optionally its branch.
  public func remove(from repository: URL, deletingBranch: Bool) async throws {
    _ = try await Self.git(["worktree", "remove", "--force", "--force", path.path], in: repository)

    guard deletingBranch, let branch else { return }
    _ = try await Self.git(["branch", "-D", branch], in: repository)
  }

  private static func git(_ arguments: [String], in repository: URL) async throws -> String {
    let result = try await run(.path("/usr/bin/git"), arguments: Arguments(arguments), workingDirectory: FilePath(repository.path), output: .string(limit: 1024 * 1024), error: .string(limit: 64 * 1024))
    guard result.terminationStatus.isSuccess else { throw EngineError.commandFailed(command: "git " + arguments.joined(separator: " "), stderr: result.standardError) }
    return result.standardOutput
  }
}
