import Foundation
import Subprocess
import System

/// A `claude` executable plus the PATH it needs. GUI apps launch with a minimal PATH,
/// so the login shell's PATH is passed on to find node and other tools the CLI runs.
public struct ClaudeInstallation: Sendable, Hashable {
  public var executable: URL
  public var searchPath: String

  public init(executable: URL, searchPath: String) {
    self.executable = executable
    self.searchPath = searchPath
  }

  /// Finds `claude` on the login shell's PATH.
  public static func locate() async throws -> ClaudeInstallation {
    let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
    let result = try await run(.path(FilePath(shell)), arguments: ["-l", "-c", "printenv PATH"], output: .string(limit: 64 * 1024), error: .discarded)
    let searchPath = result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)

    for directory in searchPath.split(separator: ":") {
      let candidate = URL(filePath: String(directory)).appending(path: "claude")
      guard FileManager.default.isExecutableFile(atPath: candidate.path) else { continue }
      return ClaudeInstallation(executable: candidate, searchPath: searchPath)
    }

    throw EngineError.executableNotFound(searchPath: searchPath)
  }
}
