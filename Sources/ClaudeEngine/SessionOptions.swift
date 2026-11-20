import Foundation

/// Launch settings for one CLI process. `--resume` does not restore flags such as
/// MCP config, added directories, settings or tool lists, so pass them on every launch.
public struct SessionOptions: Sendable {
  public var workingDirectory: URL
  /// The CLI to run. Nil finds `claude` on the login shell's PATH.
  public var installation: ClaudeInstallation?
  public var model: String?
  public var effort: String?
  public var permissionMode: PermissionMode?
  /// Session id to resume.
  public var resume: String?
  /// With `resume`, continue under a new session id.
  public var forkSession = false
  /// Id for a new session.
  public var sessionId: String?
  public var systemPrompt: String?
  public var appendSystemPrompt: String?
  public var allowedTools: [String] = []
  public var disallowedTools: [String] = []
  public var additionalDirectories: [URL] = []
  /// MCP config files or JSON strings.
  public var mcpConfigs: [String] = []
  public var strictMcpConfig = false
  /// A settings file path or JSON string.
  public var settings: String?
  public var includePartialMessages = true
  /// Turns on TaskCreate, TaskGet, TaskList and TaskUpdate, which `-p` leaves off.
  public var enableTaskTools = false
  /// Added to the inherited environment.
  public var environment: [String: String] = [:]
  /// Appended last, for flags this struct does not cover.
  public var extraArguments: [String] = []

  public init(workingDirectory: URL) {
    self.workingDirectory = workingDirectory
  }

  func environment(searchPath: String) -> [String: String] {
    var result = environment
    result["PATH"] = result["PATH"] ?? searchPath
    if enableTaskTools { result["CLAUDE_CODE_ENABLE_TODO_TOOLS"] = "1" }
    return result
  }

  func arguments(permissionPrompts: Bool) -> [String] {
    var arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose"]

    if permissionPrompts { arguments += ["--permission-prompt-tool", "stdio"] }

    if includePartialMessages { arguments.append("--include-partial-messages") }

    let valued: [(String, String?)] = [
      ("--model", model),
      ("--effort", effort),
      ("--permission-mode", permissionMode?.rawValue),
      ("--resume", resume),
      ("--session-id", sessionId),
      ("--system-prompt", systemPrompt),
      ("--append-system-prompt", appendSystemPrompt),
      ("--settings", settings),
      ("--allowedTools", allowedTools.isEmpty ? nil : allowedTools.joined(separator: ",")),
      ("--disallowedTools", disallowedTools.isEmpty ? nil : disallowedTools.joined(separator: ","))
    ]

    for (flag, value) in valued {
      guard let value else { continue }
      arguments += [flag, value]
    }

    if forkSession { arguments.append("--fork-session") }

    for directory in additionalDirectories { arguments += ["--add-dir", directory.path] }

    for config in mcpConfigs { arguments += ["--mcp-config", config] }

    if strictMcpConfig { arguments.append("--strict-mcp-config") }

    return arguments + extraArguments
  }
}
