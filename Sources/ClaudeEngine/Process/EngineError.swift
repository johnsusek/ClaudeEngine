import Foundation

public enum EngineError: Error, Sendable, Equatable {
  /// No `claude` executable on the login shell's PATH.
  case executableNotFound(searchPath: String)
  case alreadyStarted
  case notRunning
  /// The CLI exited; `stderr` holds its last lines.
  case processExited(code: Int32, signaled: Bool, stderr: String)
  /// The CLI answered a control request with an error.
  case controlError(subtype: String, message: String, code: String?)
  case timeout(subtype: String)
  case invalidResponse(String)
  /// Not a JPEG, PNG, GIF, WebP or PDF.
  case unsupportedAttachment(String)
  /// A helper command such as git failed.
  case commandFailed(command: String, stderr: String)
  /// A transcript line that did not decode as the message its type names.
  case historyLine(file: String, line: Int, reason: String)
  /// A host tool was called without an argument it needs.
  case missingArgument(String)
  /// Another process, such as `claude` in a terminal, has the session open.
  case openElsewhere(pid: Int32)
  /// A fork names a message its source transcript does not hold.
  case forkPointMissing(messageId: String)
  /// A move would put an item where `folder` already has one by that name.
  case nameTaken(name: String, folder: URL)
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
    case .historyLine(let file, let line, let reason): "Line \(line) of \(file) is unreadable: \(reason)"
    case .missingArgument(let key): "Missing argument: \(key)"
    case .openElsewhere(let pid): "Another process (pid \(pid)) has this session open."
    case .forkPointMissing(let messageId): "The conversation has no message \(messageId) to fork at."
    case .nameTaken(let name, let folder): "\(folder.path) already has an item named \(name)."
    }
  }
}
