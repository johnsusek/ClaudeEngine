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

  /// Asks before any tool outside the allow rules.
  public static let `default` = PermissionMode(rawValue: "default")
  /// Runs file edits without asking.
  public static let acceptEdits = PermissionMode(rawValue: "acceptEdits")
  /// Runs every tool without asking.
  public static let bypassPermissions = PermissionMode(rawValue: "bypassPermissions")
  /// Read-only until the user approves a plan.
  public static let plan = PermissionMode(rawValue: "plan")
  /// Denies anything the allow rules do not cover, without asking.
  public static let dontAsk = PermissionMode(rawValue: "dontAsk")
  /// A classifier decides which tool calls need a prompt.
  public static let auto = PermissionMode(rawValue: "auto")
}

/// A permission rule: a tool, optionally narrowed to matching input.
public struct PermissionRule: Sendable, Hashable, Codable {
  /// Such as `Bash` or `mcp__github`.
  public var toolName: String
  /// The part in parentheses, such as `npm test:*` in `Bash(npm test:*)`. Nil matches every call.
  public var ruleContent: String?

  public init(toolName: String, ruleContent: String? = nil) {
    self.toolName = toolName
    self.ruleContent = ruleContent
  }
}

/// A change to permission rules, offered by the CLI as a suggestion and sent back with an allow decision.
public enum PermissionUpdate: Sendable, Hashable {
  /// Where the change is saved.
  public enum Destination: String, Sendable, Codable {
    case userSettings, projectSettings, localSettings, session, cliArg
  }

  /// What a rule does to a matching call.
  public enum Behavior: String, Sendable, Codable {
    case allow, deny, ask
  }

  case addRules([PermissionRule], behavior: Behavior, destination: Destination)
  case replaceRules([PermissionRule], behavior: Behavior, destination: Destination)
  case removeRules([PermissionRule], behavior: Behavior, destination: Destination)
  case setMode(PermissionMode, destination: Destination)
  case addDirectories([String], destination: Destination)
  case removeDirectories([String], destination: Destination)
  /// An update this library does not model, kept as sent so it can be passed back.
  case unknown(JSONValue)
}

extension PermissionUpdate: Codable {
  private enum CodingKeys: String, CodingKey {
    case type, rules, behavior, destination, mode, directories
  }

  /// Anything this type does not model, such as a known type with a new field value, decodes as `unknown`.
  public init(from decoder: any Decoder) throws {
    do {
      self = try Self.modeled(from: decoder)
    } catch {
      self = .unknown(try JSONValue(from: decoder))
    }
  }

  private static func modeled(from decoder: any Decoder) throws -> PermissionUpdate {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let type = try container.decode(String.self, forKey: .type)
    let destination = try container.decode(Destination.self, forKey: .destination)

    switch type {
    case "addRules", "replaceRules", "removeRules":
      let rules = try container.decode([PermissionRule].self, forKey: .rules)
      let behavior = try container.decode(Behavior.self, forKey: .behavior)
      if type == "addRules" { return .addRules(rules, behavior: behavior, destination: destination) }
      if type == "replaceRules" { return .replaceRules(rules, behavior: behavior, destination: destination) }
      return .removeRules(rules, behavior: behavior, destination: destination)
    case "setMode":
      return .setMode(try container.decode(PermissionMode.self, forKey: .mode), destination: destination)
    case "addDirectories":
      return .addDirectories(try container.decode([String].self, forKey: .directories), destination: destination)
    case "removeDirectories":
      return .removeDirectories(try container.decode([String].self, forKey: .directories), destination: destination)
    default:
      throw DecodingError.dataCorruptedError(forKey: .type, in: container, debugDescription: "Unmodeled permission update: \(type)")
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
///
/// A ``PermissionHandler`` receives one of these and returns a ``PermissionDecision``. The helpers
/// ``fileChange()``, ``workflow``, ``plan`` and ``questions`` read the input of tools that need their own UI.
public struct PermissionRequest: Sendable {
  public let requestId: String
  /// Such as `Bash`, `Edit` or `mcp__github__create_issue`.
  public let toolName: String
  /// The name the CLI shows for the tool, when it differs from ``toolName``.
  public let displayName: String?
  /// The tool's arguments.
  public let input: JSONValue
  /// The `tool_use` block this request is for.
  public let toolUseId: String?
  /// The subagent making the call; nil for the main conversation.
  public let agentId: String?
  /// The CLI's one-line description of the call.
  public let description: String?
  /// Why the CLI asks, such as a rule or a classifier verdict.
  public let decisionReason: String?
  /// The path outside the allowed directories that triggered the prompt.
  public let blockedPath: String?
  /// Rule changes the CLI offers, such as "always allow this command". Send one back in ``PermissionDecision/allow(updatedInput:updatedPermissions:)`` to apply it.
  public let suggestions: [PermissionUpdate]
  /// Set when the tool asks a person rather than a policy, such as AskUserQuestion or ExitPlanMode.
  public let requiresUserInteraction: Bool
  /// The full request.
  public let raw: JSONValue

  /// The file a Write or Edit request would change, read from disk now.
  ///
  /// - Returns: The whole file before and after the change, or nil for other tools and for an Edit whose `old_string` is not in the file.
  /// - Throws: An error reading the file.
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

  /// The questions when the tool is AskUserQuestion, in the order asked. Empty for other tools.
  public var questions: [UserQuestion] {
    guard toolName == "AskUserQuestion" else { return [] }

    return (input["questions"]?.array ?? []).compactMap { item in
      guard let text = item["question"]?.string else { return nil }

      let options = (item["options"]?.array ?? []).compactMap { option in option["label"]?.string.map { UserQuestion.Option(label: $0, description: option["description"]?.string) } }
      return UserQuestion(question: text, header: item["header"]?.string, options: options, multiSelect: item["multiSelect"]?.bool ?? false)
    }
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
    suggestions = (try? request["permission_suggestions"]?.decode([PermissionUpdate].self)) ?? []
    raw = request
  }

  /// A request a host tool raises itself, for a call the CLI ran without asking. Show it through the same UI as your ``PermissionHandler``.
  public init(toolName: String, input: JSONValue, toolUseId: String?) {
    requestId = UUID().uuidString
    self.toolName = toolName
    displayName = nil
    self.input = input
    self.toolUseId = toolUseId
    agentId = nil
    description = nil
    decisionReason = nil
    blockedPath = nil
    requiresUserInteraction = false
    suggestions = []
    raw = ["tool_name": .string(toolName), "input": input, "tool_use_id": toolUseId.map(JSONValue.string) ?? .null]
  }
}

/// A ``PermissionHandler``'s answer to a ``PermissionRequest``.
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

/// Whole-file before and after text for rendering a diff. ``original`` is nil for a new file.
public struct FileChange: Sendable, Hashable {
  public let path: String
  public let original: String?
  public let proposed: String
}

/// A Workflow tool call: the script and the name and description it declares in `meta`.
public struct WorkflowProposal: Sendable, Hashable {
  public let script: String
  public let name: String?
  public let description: String?
}

/// One question of an AskUserQuestion request, with the options Claude offered.
public struct UserQuestion: Sendable, Hashable {
  /// One choice Claude offered. The user can also answer in their own words.
  public struct Option: Sendable, Hashable {
    public let label: String
    public let description: String?
  }

  public let question: String
  /// A short label for the question, at most 12 characters.
  public let header: String?
  public let options: [Option]
  /// Whether the user may pick several options.
  public let multiSelect: Bool
}

/// An ExitPlanMode call: the plan Claude asks the user to approve.
public struct PlanProposal: Sendable, Hashable {
  /// The plan in Markdown.
  public let text: String
  /// Where the CLI saved the plan.
  public let filePath: String?
}

extension PermissionDecision {
  /// Approves an ExitPlanMode request.
  ///
  /// - Parameter mode: The mode to continue in after plan mode.
  public static func approvePlan(continuingIn mode: PermissionMode = .default) -> PermissionDecision {
    .allow(updatedPermissions: [.setMode(mode, destination: .session)])
  }

  /// Answers an AskUserQuestion request, passing the original questions back with the answers as the CLI needs.
  ///
  /// - Parameters:
  ///   - answers: Each question's text mapped to the picked option's label, several labels joined with ", ", or the user's own words.
  ///   - request: The AskUserQuestion request being answered.
  public static func answer(_ answers: [String: String], to request: PermissionRequest) -> PermissionDecision {
    var input = request.input.object ?? [:]
    input["answers"] = .object(answers.mapValues(JSONValue.string))
    return .allow(updatedInput: .object(input))
  }

  /// Keeps Claude in plan mode with feedback to revise the plan.
  public static func rejectPlan(feedback: String) -> PermissionDecision {
    .deny(message: feedback)
  }
}

/// Answers the CLI's permission prompts. The CLI waits until it returns, and cancels its task
/// with ``SessionEvent/requestWithdrawn(requestId:)`` if the request goes away first.
///
/// @Snippet(path: "PermissionHandler")
public typealias PermissionHandler = @Sendable (PermissionRequest) async -> PermissionDecision
