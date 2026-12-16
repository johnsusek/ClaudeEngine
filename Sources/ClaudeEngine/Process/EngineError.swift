import Foundation

/// Errors the engine throws. Each has a `localizedDescription` fit to show the user.
public enum EngineError: Error, Sendable, Equatable {
  /// No `claude` executable on the login shell's PATH.
  case executableNotFound(searchPath: String)
  /// ``ClaudeSession/start()`` ran twice.
  case alreadyStarted
  /// The session has not started, or its process has exited.
  case notRunning
  /// The CLI exited; `stderr` holds its last lines.
  case processExited(code: Int32, signaled: Bool, stderr: String)
  /// The CLI answered a control request with an error.
  case controlError(subtype: String, message: String, code: String?)
  /// A control request got no reply in time.
  case timeout(subtype: String)
  /// A reply did not have the shape the engine expects.
  case invalidResponse(String)
  /// Not a JPEG, PNG, GIF, WebP or PDF.
  case unsupportedAttachment(String)
  /// A helper command such as git failed.
  case commandFailed(command: String, stderr: String)
  /// A host tool was called without an argument it needs.
  case missingArgument(String)
  /// Another process, such as `claude` in a terminal, has the session open.
  case openElsewhere(pid: Int32)
  /// A fork names a message its source transcript does not hold.
  case forkPointMissing(messageId: String)
  /// A process could not be launched or read, for example because its working directory is gone.
  case subprocessFailed(String)
}

extension EngineError: LocalizedError {
  public var errorDescription: String? {
    switch self {
    case .executableNotFound(let searchPath): "claude was not found on PATH: \(searchPath)"
    case .alreadyStarted: "The session is already running."
    case .notRunning: "The session is not running."
    case .processExited(let code, let signaled, let stderr): "claude \(signaled ? "was killed by signal" : "exited with code") \(code). \(stderr)"
    case .controlError(let subtype, let message, _): "\(subtype) failed: \(message)"
    case .timeout(let subtype): "\(subtype) timed out."
    case .invalidResponse(let detail): "Invalid response from claude: \(detail)"
    case .unsupportedAttachment(let path): "Only images and PDFs can be attached: \(path)"
    case .commandFailed(let command, let stderr): "\(command) failed: \(stderr)"
    case .missingArgument(let key): "Missing argument: \(key)"
    case .openElsewhere(let pid): "Another process (pid \(pid)) has this session open."
    case .forkPointMissing(let messageId): "The conversation has no message \(messageId) to fork at."
    case .subprocessFailed(let detail): detail
    }
  }
}
