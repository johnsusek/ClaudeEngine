import Foundation

/// Launch settings for one CLI process.
///
/// Each property maps to a CLI flag, environment variable or `initialize` field.
/// `--resume` does not restore MCP configs, added directories, settings or tool lists, so set them on every launch.
public struct SessionOptions: Sendable {
  /// The process's working directory, which is the project the session works in.
  public var workingDirectory: URL
  /// The CLI to run. Nil finds `claude` on the login shell's PATH.
  public var installation: ClaudeInstallation?
  /// `--model`: an alias such as `opus` or a model id.
  public var model: String?
  /// `--effort`: `low`, `medium`, `high`, `xhigh` or `max`.
  public var effort: String?
  /// What thinking blocks carry. Nil leaves the CLI's default, which sends them with empty text.
  public var thinkingDisplay: ThinkingDisplay?
  /// `--permission-mode`.
  public var permissionMode: PermissionMode?
  /// Session id to resume.
  public var resume: String?
  /// With ``resume``, keep history up to and including this message uuid. Rewinds the conversation.
  public var resumeSessionAt: String?
  /// With ``resume``, continue under a new session id.
  public var forkSession = false
  /// Runs the session in a new git worktree at `<repo>/.claude/worktrees/<name>`.
  public var worktree: WorktreeRequest?
  /// Id for a new session.
  public var sessionId: String?
  /// Replaces the default system prompt.
  public var systemPrompt: String?
  /// Added to the end of the system prompt.
  public var appendSystemPrompt: String?
  /// Tools that run without a permission prompt, as permission rules such as `Bash(git status:*)`.
  public var allowedTools: [String] = []
  /// Tools removed from the model's tool list.
  public var disallowedTools: [String] = []
  /// `--tools`: the only built-in tools the session has. Empty gives it none; nil leaves the full set.
  public var tools: [String]?
  /// `--setting-sources`: which settings files load, from `user`, `project` and `local`. Empty loads none, so no hooks, permission
  /// rules, MCP servers, output style or skills from any of them; nil loads all three.
  public var settingSources: [String]?
  /// `--no-session-persistence`: writes no transcript, so the session cannot be resumed and lists nowhere.
  public var noSessionPersistence = false
  /// `--restricted`: tools refuse paths outside the working directory and ``additionalDirectories`` with an error instead of asking.
  public var restricted = false
  /// Directories outside ``workingDirectory`` that tools may read and edit.
  public var additionalDirectories: [URL] = []
  /// MCP config files or JSON strings.
  public var mcpConfigs: [String] = []
  /// Uses only the servers in ``mcpConfigs``, ignoring MCP servers from settings files.
  public var strictMcpConfig = false
  /// A settings file path or JSON string.
  public var settings: String?
  /// Streams output as ``StreamEvent`` messages while the model writes it.
  public var includePartialMessages = true
  /// Turns on TaskCreate, TaskGet, TaskList and TaskUpdate, which `-p` leaves off.
  public var enableTaskTools = false
  /// Backs up files before Edit and Write change them so ``ClaudeSession/rewindFiles(to:dryRun:)`` can restore them. Bash changes are not tracked.
  public var enableFileCheckpointing = false
  /// Echoes each sent user message back as a `user` message with `isReplay`, confirming when it was taken.
  public var replayUserMessages = false
  /// Asks for a predicted next prompt after each turn, sent as a `prompt_suggestion` message. Each one is another model request.
  public var promptSuggestions = false
  /// Asks for a model-written one-line status on each running subagent, sent as `task_progress` summaries.
  public var agentProgressSummaries = false
  /// Added to the inherited environment.
  public var environment: [String: String] = [:]
  /// Appended last, for flags this struct does not cover.
  public var extraArguments: [String] = []

  /// What ``thinkingDisplay`` asks the CLI to put in thinking blocks.
  public enum ThinkingDisplay: String, Sendable {
    /// A prose summary of the thinking.
    case summarized
    /// No thinking text, only the signature.
    case omitted
    /// One short title per stretch of thinking. The API accepts it only from sessions Anthropic hosts.
    case highlights
  }

  /// Which worktree ``worktree`` creates.
  public enum WorktreeRequest: Sendable, Hashable {
    /// A worktree with a generated name.
    case automatic
    /// A worktree with this name.
    case named(String)
  }

  /// Creates options with every flag at the CLI's default, except ``includePartialMessages``.
  public init(workingDirectory: URL) {
    self.workingDirectory = workingDirectory
  }

  /// The `initialize` request's fields. The CLI reads these only from the request, not from flags.
  func initializeFields(hostServers: [String]) -> [String: JSONValue] {
    var fields: [String: JSONValue] = [:]
    if !hostServers.isEmpty { fields["sdkMcpServers"] = .array(hostServers.map { .string($0) }) }
    if promptSuggestions { fields["promptSuggestions"] = true }
    if agentProgressSummaries { fields["agentProgressSummaries"] = true }
    return fields
  }

  func environment(searchPath: String) -> [String: String] {
    var result = environment
    result["PATH"] = result["PATH"] ?? searchPath
    result["CLAUDE_CODE_EMIT_SESSION_STATE_EVENTS"] = "1"
    if enableTaskTools { result["CLAUDE_CODE_ENABLE_TODO_TOOLS"] = "1" }
    if enableFileCheckpointing { result["CLAUDE_CODE_ENABLE_SDK_FILE_CHECKPOINTING"] = "true" }
    return result
  }

  func arguments(permissionPrompts: Bool) -> [String] {
    var arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose"]

    if permissionPrompts { arguments += ["--permission-prompt-tool", "stdio"] }

    if includePartialMessages { arguments.append("--include-partial-messages") }

    let valued: [(String, String?)] = [
      ("--model", model),
      ("--effort", effort),
      ("--thinking-display", thinkingDisplay?.rawValue),
      ("--permission-mode", permissionMode?.rawValue),
      ("--resume", resume),
      ("--resume-session-at", resumeSessionAt),
      ("--session-id", sessionId),
      ("--system-prompt", systemPrompt),
      ("--append-system-prompt", appendSystemPrompt),
      ("--settings", settings),
      ("--allowedTools", allowedTools.isEmpty ? nil : allowedTools.joined(separator: ",")),
      ("--disallowedTools", disallowedTools.isEmpty ? nil : disallowedTools.joined(separator: ",")),
      ("--tools", tools?.joined(separator: ",")),
      ("--setting-sources", settingSources?.joined(separator: ","))
    ]

    for (flag, value) in valued {
      guard let value else { continue }
      arguments += [flag, value]
    }

    if forkSession { arguments.append("--fork-session") }

    if replayUserMessages { arguments.append("--replay-user-messages") }

    if noSessionPersistence { arguments.append("--no-session-persistence") }

    if restricted { arguments.append("--restricted") }

    switch worktree {
    case .automatic: arguments.append("--worktree")
    case .named(let name): arguments += ["--worktree", name]
    case nil: break
    }

    for directory in additionalDirectories { arguments += ["--add-dir", directory.path] }

    for config in mcpConfigs { arguments += ["--mcp-config", config] }

    if strictMcpConfig { arguments.append("--strict-mcp-config") }

    return arguments + extraArguments
  }
}
