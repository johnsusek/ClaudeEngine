import Foundation
import Subprocess
import System

/// A `claude` executable plus the PATH it needs. GUI apps launch with a minimal PATH,
/// so the login shell's PATH is passed on to find node and other tools the CLI runs.
public struct ClaudeInstallation: Sendable, Hashable {
  /// The `claude` binary.
  public var executable: URL
  /// The PATH the CLI runs with.
  public var searchPath: String

  public init(executable: URL, searchPath: String) {
    self.executable = executable
    self.searchPath = searchPath
  }

  /// Finds `claude` on the PATH of an interactive login shell, the kind that reads `.zshrc` and `.bashrc`.
  ///
  /// - Parameter shell: The shell to ask. Defaults to the user's `SHELL`.
  /// - Throws: ``EngineError/executableNotFound(searchPath:)`` when no directory on the PATH has `claude`,
  ///   or ``EngineError/commandFailed(command:stderr:)`` when the shell does not print its PATH within 20 seconds.
  public static func locate(shell: String = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh") async throws -> ClaudeInstallation {
    let marker = "__CLAUDE_ENGINE_PATH__"
    // Keeps oh-my-zsh from prompting for an update or starting tmux.
    let quietStartup = ["DISABLE_AUTO_UPDATE": "true", "ZSH_TMUX_AUTOSTARTED": "true", "ZSH_TMUX_AUTOSTART": "false"]

    let output = try await withThrowingTaskGroup(of: String.self) { group in
      group.addTask {
        var platformOptions = PlatformOptions()
        // With no controlling terminal, an interactive shell cannot stop itself on SIGTTOU.
        platformOptions.createSession = true
        // The markers skip whatever the shell's startup files print.
        return try await run(.path(FilePath(shell)), arguments: ["-l", "-i", "-c", "echo \(marker); printenv PATH; echo \(marker)"], environment: .inherit.updating(environmentOverrides(quietStartup)), platformOptions: platformOptions, output: .string(limit: 1024 * 1024), error: .discarded).standardOutput
      }

      group.addTask {
        try await Task.sleep(for: .seconds(20))
        throw EngineError.commandFailed(command: shell, stderr: "Timed out reading PATH from the login shell.")
      }

      defer { group.cancelAll() }
      return try await group.next() ?? ""
    }

    let sections = output.components(separatedBy: marker)
    guard sections.count == 3 else { throw EngineError.commandFailed(command: shell, stderr: "The login shell did not print PATH.") }
    let searchPath = sections[1].trimmingCharacters(in: .whitespacesAndNewlines)

    for directory in searchPath.split(separator: ":") {
      let candidate = URL(filePath: String(directory)).appending(path: "claude")
      guard FileManager.default.isExecutableFile(atPath: candidate.path) else { continue }
      return ClaudeInstallation(executable: candidate, searchPath: searchPath)
    }

    throw EngineError.executableNotFound(searchPath: searchPath)
  }
}
