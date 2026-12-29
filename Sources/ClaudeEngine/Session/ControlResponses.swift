import Foundation

/// A slash command or skill the CLI offers.
public struct SlashCommand: Sendable, Decodable, Hashable {
  /// The name without its slash.
  public let name: String
  public let description: String
  /// Placeholder text for the arguments, such as `<file>`; empty when it takes none.
  public let argumentHint: String
  public let aliases: [String]?
  /// True for the CLI's own entries: commands such as `clear` and bundled skills such as `code-review`.
  public let builtin: Bool?
}

/// The `initialize` reply: what this CLI offers before any turn runs.
public struct InitializeInfo: Sendable, Decodable {
  /// A subagent type the model can start.
  public struct Agent: Sendable, Decodable, Hashable {
    public let name: String
    public let description: String
    public let model: String?
  }

  /// Codable so an app can keep the last list for a conversation with no process running.
  public struct Model: Sendable, Codable, Hashable {
    /// What to pass to ``ClaudeSession/setModel(_:)``, such as `opus`.
    public let value: String
    public let displayName: String
    public let description: String
    /// The model id the alias resolves to now.
    public let resolvedModel: String?
    public let supportedEffortLevels: [String]?
    public let supportsFastMode: Bool?
    public let supportsAutoMode: Bool?
  }

  /// The logged-in account.
  public struct Account: Sendable, Decodable, Hashable {
    public let email: String?
    public let organization: String?
    public let subscriptionType: String?
    public let tokenSource: String?
    public let apiKeySource: String?
    public let apiProvider: String?
  }

  public let commands: [SlashCommand]
  public let agents: [Agent]
  /// The models the account can pick, for a model menu.
  public let models: [Model]
  public let account: Account
  /// The current output style.
  public let outputStyle: String
  public let availableOutputStyles: [String]
  public let claudeCodeVersion: String?
  /// The mode the session launched in. Later changes arrive as `system/status` frames.
  public let currentPermissionMode: PermissionMode?
  /// off, on or cooldown. A stream-json session starts off until ``ClaudeSession/setFastMode(_:)`` opts in.
  public let fastModeState: String?

  private enum CodingKeys: String, CodingKey {
    case commands, agents, models, account
    case outputStyle = "output_style"
    case availableOutputStyles = "available_output_styles"
    case claudeCodeVersion = "claude_code_version"
    case currentPermissionMode = "current_permission_mode"
    case fastModeState = "fast_mode_state"
  }
}

/// The `applied` part of the `get_settings` reply: what the next request will run with.
public struct AppliedSettings: Sendable, Decodable, Hashable {
  /// The resolved model id, such as `claude-opus-5-5`.
  public let model: String?
  /// low, medium, high, xhigh or max. Nil for a model without effort levels.
  public let effort: String?
}

/// How full the context window is, from ``ClaudeSession/contextUsage(summary:)``.
public struct ContextUsage: Sendable, Decodable {
  /// One kind of content in the context, such as the system prompt, tools or messages.
  public struct Category: Sendable, Decodable, Hashable {
    public let id: String?
    public let name: String
    public let tokens: Int
    public let kind: String
    public let isDeferred: Bool?
  }

  /// A skill Claude can load by itself. `path` is nil for a built-in skill.
  public struct Skill: Sendable, Codable, Hashable {
    public let name: String
    /// projectSettings, userSettings, plugin, syncedSkills or built-in.
    public let source: String
    public let path: String?
    public let pluginName: String?
    public let pluginId: String?
    public let tokens: Int?
  }

  /// The skills in the context, present in a summary reply.
  public struct Skills: Sendable, Decodable, Hashable {
    public let totalSkills: Int
    public let includedSkills: Int
    public let tokens: Int
    public let skillFrontmatter: [Skill]
  }

  public let categories: [Category]
  public let skills: Skills?
  public let totalTokens: Int
  public let maxTokens: Int
  /// From 0 to 100.
  public let percentage: Double
  public let model: String
}

/// One MCP server's state, from ``ClaudeSession/mcpStatus()``.
public struct McpServerStatus: Sendable, Decodable, Hashable {
  public struct Tool: Sendable, Decodable, Hashable {
    public let name: String
    public let description: String?
  }

  public let name: String
  /// connected, failed, needs-auth, pending or disabled.
  public let status: String
  public let error: String?
  public let scope: String?
  public let source: String?
  public let tools: [Tool]?
}

/// The `get_usage` reply: session totals and plan limits. ``raw`` holds the rest of the reply.
public struct PlanUsage: Sendable, Decodable {
  public struct SessionTotals: Sendable, Decodable, Hashable {
    /// A client-side estimate; subscription users are not billed this amount.
    public let totalCostUsd: Double
    public let totalApiDurationMs: Int
    public let totalDurationMs: Int
    public let totalLinesAdded: Int
    public let totalLinesRemoved: Int

    private enum CodingKeys: String, CodingKey {
      case totalCostUsd = "total_cost_usd"
      case totalApiDurationMs = "total_api_duration_ms"
      case totalDurationMs = "total_duration_ms"
      case totalLinesAdded = "total_lines_added"
      case totalLinesRemoved = "total_lines_removed"
    }
  }

  /// One plan limit, such as the five-hour session window or a weekly cap.
  public struct Limit: Sendable, Decodable, Hashable {
    public let kind: String
    public let group: String
    public let percent: Double
    /// normal, warning or critical.
    public let severity: String
    /// ISO 8601.
    public let resetsAt: String?
    public let isActive: Bool
    public let scopeName: String?

    private enum CodingKeys: String, CodingKey {
      case kind, group, percent, severity, scope
      case resetsAt = "resets_at"
      case isActive = "is_active"
    }

    public init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      kind = try container.decode(String.self, forKey: .kind)
      group = try container.decode(String.self, forKey: .group)
      percent = try container.decode(Double.self, forKey: .percent)
      severity = try container.decode(String.self, forKey: .severity)
      resetsAt = try container.decodeIfPresent(String.self, forKey: .resetsAt)
      isActive = try container.decodeIfPresent(Bool.self, forKey: .isActive) ?? false
      scopeName = try container.decodeIfPresent(JSONValue.self, forKey: .scope)?["model"]?["display_name"]?.string
    }
  }

  /// Usage credits, which pay for work once a plan limit is used up. Amounts are credits, not money.
  public struct Credits: Sendable, Hashable {
    /// Credits spent this month.
    public let spent: Double
    /// The monthly cap; nil when there is none.
    public let cap: Double?
    /// normal, warning or critical.
    public let severity: String
    /// Whether the cap is reached, which stops work until a limit resets.
    public let isCapReached: Bool

    public init(spent: Double, cap: Double?, severity: String, isCapReached: Bool) {
      self.spent = spent
      self.cap = cap
      self.severity = severity
      self.isCapReached = isCapReached
    }

    /// Credits left before the cap; nil when there is no cap.
    public var remaining: Double? { cap.map { max($0 - spent, 0) } }
  }

  public let session: SessionTotals
  public let subscriptionType: String?
  public let rateLimitsAvailable: Bool
  public let limits: [Limit]
  /// Nil when credits are off.
  public let credits: Credits?
  public internal(set) var raw: JSONValue = .null

  private enum CodingKeys: String, CodingKey {
    case session
    case subscriptionType = "subscription_type"
    case rateLimitsAvailable = "rate_limits_available"
    case rateLimits = "rate_limits"
  }

  private enum RateLimitKeys: String, CodingKey {
    case limits, spend
    case extraUsage = "extra_usage"
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    session = try container.decode(SessionTotals.self, forKey: .session)
    subscriptionType = try container.decodeIfPresent(String.self, forKey: .subscriptionType)
    rateLimitsAvailable = try container.decodeIfPresent(Bool.self, forKey: .rateLimitsAvailable) ?? false
    let hasRateLimits = try container.contains(.rateLimits) && !container.decodeNil(forKey: .rateLimits)
    let rateLimits = hasRateLimits ? try container.nestedContainer(keyedBy: RateLimitKeys.self, forKey: .rateLimits) : nil
    limits = try rateLimits?.decodeIfPresent([Limit].self, forKey: .limits) ?? []
    credits = Self.credits(spend: try rateLimits?.decodeIfPresent(JSONValue.self, forKey: .spend), extra: try rateLimits?.decodeIfPresent(JSONValue.self, forKey: .extraUsage))
  }

  /// `spend` holds the amounts as credits, each `amount_minor` scaled by `10^exponent`; `extra_usage` says whether the cap is reached.
  private static func credits(spend: JSONValue?, extra: JSONValue?) -> Credits? {
    guard let spend, spend["enabled"]?.bool == true, extra?["is_enabled"]?.bool != false else { return nil }

    let amount = { (value: JSONValue?) -> Double? in
      guard let minor = value?["amount_minor"]?.number else { return nil }

      return minor / pow(10, value?["exponent"]?.number ?? 0)
    }
    return Credits(spent: amount(spend["spent"]?["credits"]) ?? 0, cap: amount(spend["cap"]?["credits"]), severity: spend["severity"]?.string ?? "normal", isCapReached: extra?["spend_limit_reached"]?.bool == true)
  }
}

/// The reply to ``ClaudeSession/setMcpServers(_:)``.
public struct McpSetServersResult: Sendable, Hashable, Decodable {
  public let added: [String]
  public let removed: [String]
  /// Server name to error message.
  public let errors: [String: String]
}

/// What ``ClaudeSession/reloadPlugins()`` found on disk.
public struct PluginReload: Sendable, Decodable {
  public struct Plugin: Sendable, Decodable, Hashable {
    public let name: String
    public let path: String
    public let source: String?
    public let version: String?
  }

  public let commands: [SlashCommand]
  public let agents: [InitializeInfo.Agent]
  public let plugins: [Plugin]
  public let mcpServers: [McpServerStatus]
  public let errorCount: Int

  private enum CodingKeys: String, CodingKey {
    case commands, agents, plugins, mcpServers
    case errorCount = "error_count"
  }
}

/// A settings file ``ClaudeSession/updateSettings(_:in:)`` can write.
public enum SettingsFile: String, Sendable {
  /// `.claude/settings.local.json` in the project, which git ignores.
  case localSettings
  /// `~/.claude/settings.json`.
  case userSettings
}

/// Every permission rule in force, from ``ClaudeSession/permissionRules()``.
public struct PermissionRules: Sendable, Decodable, Hashable {
  public struct Rule: Sendable, Decodable, Hashable {
    /// allow, deny or ask.
    public let behavior: String
    /// userSettings, projectSettings, localSettings, session, cliArg, policySettings and others.
    public let source: String
    /// Such as `Bash(npm test:*)`.
    public let rule: String
    /// persistent, session or readonly.
    public let editability: String
    /// Set when a higher-priority source overrides the rule.
    public let notInEffect: Bool?
  }

  /// A directory tools may read and edit.
  public struct Directory: Sendable, Decodable, Hashable {
    public let path: String
    public let source: String
  }

  public let rules: [Rule]
  public let workspaceDirectories: [Directory]
  public let originalCwd: String
  /// Set when managed policy allows only its own rules.
  public let managedOnly: Bool
}

/// Configured hooks, from ``ClaudeSession/hooks()``.
public struct HooksListing: Sendable, Decodable, Hashable {
  /// A hook event, such as `PreToolUse`.
  public struct Event: Sendable, Decodable, Hashable {
    public let name: String
    public let summary: String
    public let supportsMatcher: Bool
  }

  /// One configured hook.
  public struct Hook: Sendable, Decodable, Hashable {
    public let event: String
    public let matcher: String
    public let source: String
    public let sourceLabel: String
    public let pluginName: String?
    /// command, http, prompt, agent or mcp.
    public let type: String
    public let displayText: String
  }

  public let eventCatalog: [Event]
  public let hooks: [Hook]
}

/// The tail of a background task's output, from ``ClaudeSession/taskOutput(_:)``.
public struct TaskOutput: Sendable, Decodable, Hashable {
  public let output: String
  /// The size of the whole output.
  public let totalBytes: Int
  /// Set when ``output`` is only the end of it.
  public let truncated: Bool

  private enum CodingKeys: String, CodingKey {
    case output, truncated
    case totalBytes = "total_bytes"
  }
}

/// The reply to ``ClaudeSession/rewindFiles(to:dryRun:)``.
public struct RewindResult: Sendable, Hashable, Decodable {
  public let canRewind: Bool
  /// Why the rewind could not run.
  public let error: String?
  /// Reported by dry runs.
  public let filesChanged: [String]?
  public let insertions: Int?
  public let deletions: Int?
}

/// The reply to ``ClaudeSession/interrupt(cancelQueued:)``.
public struct InterruptReceipt: Sendable, Hashable, Decodable {
  /// Uuids of queued user messages that will still run.
  public let stillQueued: [String]
  /// Uuids cancelled because the interrupt set `cancelQueued`.
  public let cancelled: [String]

  private enum CodingKeys: String, CodingKey {
    case stillQueued = "still_queued"
    case cancelled
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    stillQueued = try container.decodeIfPresent([String].self, forKey: .stillQueued) ?? []
    cancelled = try container.decodeIfPresent([String].self, forKey: .cancelled) ?? []
  }
}

extension JSONValue {
  init(encodable: some Encodable) throws {
    self = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(encodable))
  }
}
