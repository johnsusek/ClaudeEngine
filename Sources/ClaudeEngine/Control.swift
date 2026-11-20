import Foundation

/// A permission mode. Open-ended so a mode added by a newer CLI still decodes.
public struct PermissionMode: RawRepresentable, Sendable, Hashable, Codable {
  public let rawValue: String
  public init(rawValue: String) { self.rawValue = rawValue }
  public init(from decoder: any Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(rawValue)
  }

  public static let `default` = PermissionMode(rawValue: "default")
  public static let acceptEdits = PermissionMode(rawValue: "acceptEdits")
  public static let bypassPermissions = PermissionMode(rawValue: "bypassPermissions")
  public static let plan = PermissionMode(rawValue: "plan")
  public static let dontAsk = PermissionMode(rawValue: "dontAsk")
  public static let auto = PermissionMode(rawValue: "auto")
}

public struct PermissionRule: Sendable, Hashable, Codable {
  public var toolName: String
  public var ruleContent: String?

  public init(toolName: String, ruleContent: String? = nil) {
    self.toolName = toolName
    self.ruleContent = ruleContent
  }
}

/// A change to permission rules, offered by the CLI as a suggestion and sent back with an allow decision.
public enum PermissionUpdate: Sendable, Hashable {
  public enum Destination: String, Sendable, Codable {
    case userSettings, projectSettings, localSettings, session, cliArg
  }

  public enum Behavior: String, Sendable, Codable {
    case allow, deny, ask
  }

  case addRules([PermissionRule], behavior: Behavior, destination: Destination)
  case replaceRules([PermissionRule], behavior: Behavior, destination: Destination)
  case removeRules([PermissionRule], behavior: Behavior, destination: Destination)
  case setMode(PermissionMode, destination: Destination)
  case addDirectories([String], destination: Destination)
  case removeDirectories([String], destination: Destination)
  case unknown(JSONValue)
}

extension PermissionUpdate: Codable {
  private enum CodingKeys: String, CodingKey {
    case type, rules, behavior, destination, mode, directories
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let type = try container.decode(String.self, forKey: .type)
    let destination = try? container.decode(Destination.self, forKey: .destination)
    guard let destination else {
      self = .unknown(try JSONValue(from: decoder))
      return
    }

    switch type {
    case "addRules", "replaceRules", "removeRules":
      let rules = try container.decode([PermissionRule].self, forKey: .rules)
      let behavior = try container.decode(Behavior.self, forKey: .behavior)
      if type == "addRules" {
        self = .addRules(rules, behavior: behavior, destination: destination)
      } else if type == "replaceRules" {
        self = .replaceRules(rules, behavior: behavior, destination: destination)
      } else {
        self = .removeRules(rules, behavior: behavior, destination: destination)
      }
    case "setMode":
      self = .setMode(try container.decode(PermissionMode.self, forKey: .mode), destination: destination)
    case "addDirectories":
      self = .addDirectories(try container.decode([String].self, forKey: .directories), destination: destination)
    case "removeDirectories":
      self = .removeDirectories(try container.decode([String].self, forKey: .directories), destination: destination)
    default:
      self = .unknown(try JSONValue(from: decoder))
    }
  }

  public func encode(to encoder: any Encoder) throws {
    if case .unknown(let raw) = self {
      try raw.encode(to: encoder)
      return
    }

    var container = encoder.container(keyedBy: CodingKeys.self)

    switch self {
    case .addRules(let rules, let behavior, let destination), .replaceRules(let rules, let behavior, let destination), .removeRules(let rules, let behavior, let destination):
      try container.encode(rules, forKey: .rules)
      try container.encode(behavior, forKey: .behavior)
      try container.encode(destination, forKey: .destination)
    case .setMode(let mode, let destination):
      try container.encode(mode, forKey: .mode)
      try container.encode(destination, forKey: .destination)
    case .addDirectories(let directories, let destination), .removeDirectories(let directories, let destination):
      try container.encode(directories, forKey: .directories)
      try container.encode(destination, forKey: .destination)
    case .unknown:
      break
    }

    try container.encode(typeName, forKey: .type)
  }

  private var typeName: String {
    switch self {
    case .addRules: "addRules"
    case .replaceRules: "replaceRules"
    case .removeRules: "removeRules"
    case .setMode: "setMode"
    case .addDirectories: "addDirectories"
    case .removeDirectories: "removeDirectories"
    case .unknown(let raw): raw["type"]?.string ?? ""
    }
  }
}

/// The CLI asking the host whether a tool call may run.
public struct PermissionRequest: Sendable {
  public let requestId: String
  public let toolName: String
  public let displayName: String?
  public let input: JSONValue
  public let toolUseId: String?
  public let agentId: String?
  public let description: String?
  public let decisionReason: String?
  public let blockedPath: String?
  public let suggestions: [PermissionUpdate]
  /// Set when the tool asks a person rather than a policy, such as AskUserQuestion or ExitPlanMode.
  public let requiresUserInteraction: Bool
  public let raw: JSONValue

  /// The file a Write or Edit request would change, read from disk now. Nil for other tools.
  public func fileChange() throws -> FileChange? {
    guard toolName == "Write" || toolName == "Edit", let path = input["file_path"]?.string else { return nil }
    let original = FileManager.default.fileExists(atPath: path) ? try String(contentsOfFile: path, encoding: .utf8) : nil

    if toolName == "Write" { return FileChange(path: path, original: original, proposed: input["content"]?.string ?? "") }

    guard let original, let oldString = input["old_string"]?.string, let newString = input["new_string"]?.string, let range = original.range(of: oldString) else { return nil }

    if input["replace_all"]?.bool == true { return FileChange(path: path, original: original, proposed: original.replacingOccurrences(of: oldString, with: newString)) }

    return FileChange(path: path, original: original, proposed: original.replacingCharacters(in: range, with: newString))
  }

  /// The script and its declared name when the tool is Workflow.
  public var workflow: WorkflowProposal? {
    guard toolName == "Workflow" else { return nil }
    let script = input["script"]?.string ?? ""

    func metaField(_ field: String) -> String? {
      guard let range = script.range(of: #"\b"# + field + #"\s*:\s*['"`][^'"`]*"#, options: .regularExpression) else { return nil }
      let match = script[range]
      guard let quote = match.firstIndex(where: { "'\"`".contains($0) }) else { return nil }
      return String(match[match.index(after: quote)...])
    }

    return WorkflowProposal(script: script, name: input["name"]?.string ?? metaField("name"), description: input["description"]?.string ?? metaField("description"))
  }

  /// The proposed plan when the tool is ExitPlanMode.
  public var plan: PlanProposal? {
    guard toolName == "ExitPlanMode" else { return nil }
    return PlanProposal(text: input["plan"]?.string ?? "", filePath: input["planFilePath"]?.string)
  }

  init(requestId: String, request: JSONValue) throws {
    guard let toolName = request["tool_name"]?.string else { throw EngineError.invalidResponse("can_use_tool without tool_name") }
    self.requestId = requestId
    self.toolName = toolName
    displayName = request["display_name"]?.string
    input = request["input"] ?? [:]
    toolUseId = request["tool_use_id"]?.string
    agentId = request["agent_id"]?.string
    description = request["description"]?.string
    decisionReason = request["decision_reason"]?.string
    blockedPath = request["blocked_path"]?.string
    requiresUserInteraction = request["requires_user_interaction"]?.bool ?? false
    suggestions = try request["permission_suggestions"]?.decode([PermissionUpdate].self) ?? []
    raw = request
  }
}

public enum PermissionDecision: Sendable, Hashable {
  /// `updatedInput` replaces the tool input; nil runs the original input.
  case allow(updatedInput: JSONValue? = nil, updatedPermissions: [PermissionUpdate] = [])
  /// `interrupt` also stops the turn.
  case deny(message: String, interrupt: Bool = false)

  func json(for request: PermissionRequest) throws -> JSONValue {
    var fields: [String: JSONValue] = [:]

    switch self {
    case .allow(let updatedInput, let updatedPermissions):
      fields["behavior"] = "allow"
      fields["updatedInput"] = updatedInput ?? request.input
      if !updatedPermissions.isEmpty { fields["updatedPermissions"] = try JSONValue(encodable: updatedPermissions) }
    case .deny(let message, let interrupt):
      fields["behavior"] = "deny"
      fields["message"] = .string(message)
      if interrupt { fields["interrupt"] = true }
    }

    if let toolUseId = request.toolUseId { fields["toolUseID"] = .string(toolUseId) }
    return .object(fields)
  }
}

/// Whole-file before and after text for rendering a diff. `original` is nil for a new file.
public struct FileChange: Sendable, Hashable {
  public let path: String
  public let original: String?
  public let proposed: String
}

public struct WorkflowProposal: Sendable, Hashable {
  public let script: String
  public let name: String?
  public let description: String?
}

public struct PlanProposal: Sendable, Hashable {
  public let text: String
  public let filePath: String?
}

extension PermissionDecision {
  /// Approves an ExitPlanMode request and leaves plan mode for `mode`.
  public static func approvePlan(continuingIn mode: PermissionMode = .default) -> PermissionDecision {
    .allow(updatedPermissions: [.setMode(mode, destination: .session)])
  }

  /// Keeps Claude in plan mode with feedback to revise the plan.
  public static func rejectPlan(feedback: String) -> PermissionDecision {
    .deny(message: feedback)
  }
}

public typealias PermissionHandler = @Sendable (PermissionRequest) async -> PermissionDecision

/// The `initialize` reply: what this CLI offers before any turn runs.
public struct SlashCommand: Sendable, Decodable, Hashable {
  public let name: String
  public let description: String
  public let argumentHint: String
  public let aliases: [String]?
}

public struct InitializeInfo: Sendable, Decodable {

  public struct Agent: Sendable, Decodable, Hashable {
    public let name: String
    public let description: String
    public let model: String?
  }

  public struct Model: Sendable, Decodable, Hashable {
    public let value: String
    public let displayName: String
    public let description: String
    public let resolvedModel: String?
    public let supportedEffortLevels: [String]?
    public let supportsFastMode: Bool?
    public let supportsAutoMode: Bool?
  }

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
  public let models: [Model]
  public let account: Account
  public let outputStyle: String
  public let availableOutputStyles: [String]
  public let claudeCodeVersion: String?

  private enum CodingKeys: String, CodingKey {
    case commands, agents, models, account
    case outputStyle = "output_style"
    case availableOutputStyles = "available_output_styles"
    case claudeCodeVersion = "claude_code_version"
  }
}

public struct ContextUsage: Sendable, Decodable {
  public struct Category: Sendable, Decodable, Hashable {
    public let id: String?
    public let name: String
    public let tokens: Int
    public let kind: String
    public let isDeferred: Bool?
  }

  public let categories: [Category]
  public let totalTokens: Int
  public let maxTokens: Int
  public let percentage: Double
  public let model: String
}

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

/// The `get_usage` reply: session totals and plan limits. `raw` holds the rest of the reply.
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

  public let session: SessionTotals
  public let subscriptionType: String?
  public let rateLimitsAvailable: Bool
  public let limits: [Limit]
  public internal(set) var raw: JSONValue = .null

  private enum CodingKeys: String, CodingKey {
    case session
    case subscriptionType = "subscription_type"
    case rateLimitsAvailable = "rate_limits_available"
    case rateLimits = "rate_limits"
  }

  private enum RateLimitKeys: String, CodingKey {
    case limits
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    session = try container.decode(SessionTotals.self, forKey: .session)
    subscriptionType = try container.decodeIfPresent(String.self, forKey: .subscriptionType)
    rateLimitsAvailable = try container.decodeIfPresent(Bool.self, forKey: .rateLimitsAvailable) ?? false
    let rateLimits = try? container.nestedContainer(keyedBy: RateLimitKeys.self, forKey: .rateLimits)
    limits = try rateLimits?.decodeIfPresent([Limit].self, forKey: .limits) ?? []
  }
}

public struct McpSetServersResult: Sendable, Hashable, Decodable {
  public let added: [String]
  public let removed: [String]
  /// Server name to error message.
  public let errors: [String: String]
}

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

public enum SettingsFile: String, Sendable {
  case localSettings, userSettings
}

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
    public let notInEffect: Bool?
  }

  public struct Directory: Sendable, Decodable, Hashable {
    public let path: String
    public let source: String
  }

  public let rules: [Rule]
  public let workspaceDirectories: [Directory]
  public let originalCwd: String
  public let managedOnly: Bool
}

public struct HooksListing: Sendable, Decodable, Hashable {
  public struct Event: Sendable, Decodable, Hashable {
    public let name: String
    public let summary: String
    public let supportsMatcher: Bool
  }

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

public struct TaskOutput: Sendable, Decodable, Hashable {
  public let output: String
  public let totalBytes: Int
  public let truncated: Bool

  private enum CodingKeys: String, CodingKey {
    case output, truncated
    case totalBytes = "total_bytes"
  }
}

public struct RewindResult: Sendable, Hashable, Decodable {
  public let canRewind: Bool
  public let error: String?
  /// Reported by dry runs.
  public let filesChanged: [String]?
  public let insertions: Int?
  public let deletions: Int?
}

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
