import Foundation

/// One-shot `claude` subcommands for configuration that lives outside a session:
/// plugins, marketplaces and MCP server config. Running sessions pick up changes
/// through `reloadPlugins()`.
public struct ClaudeCLI: Sendable {
  public enum Scope: String, Sendable {
    case local, user, project
  }

  public let installation: ClaudeInstallation
  /// Commands run here, which matters for project and local scope.
  public var workingDirectory: URL

  public init(installation: ClaudeInstallation, workingDirectory: URL) {
    self.installation = installation
    self.workingDirectory = workingDirectory
  }

  /// Runs `claude <arguments>` and returns stdout. A non-zero exit throws `commandFailed`.
  public func run(_ arguments: [String]) async throws -> String {
    try await runCommand(installation.executable, arguments, in: workingDirectory, environment: ["PATH": installation.searchPath])
  }

  func runJSON(_ arguments: [String]) async throws -> JSONValue {
    let output = try await run(arguments)

    do {
      return try JSONValue(parsing: Data(output.utf8))
    } catch {
      throw EngineError.invalidResponse("claude \(arguments.joined(separator: " ")): \(error)")
    }
  }

  // MARK: - Plugins

  public func plugins(includeAvailable: Bool = false) async throws -> PluginCatalog {
    let payload = try await runJSON(["plugin", "list", "--json"] + (includeAvailable ? ["--available"] : []))
    var catalog = try payload.decode(PluginCatalog.self)
    catalog.raw = payload
    return catalog
  }

  /// `plugin` is `name` or `name@marketplace`. Returns the CLI's JSON result line; a
  /// marketplace-declared command must be accepted by passing its sha256 back as `acceptCommand`.
  @discardableResult
  public func installPlugin(_ plugin: String, scope: Scope = .user, acceptCommand: String? = nil) async throws -> JSONValue {
    try await runJSON(["plugin", "install", plugin, "--json", "--scope", scope.rawValue] + (acceptCommand.map { ["--accept-command", $0] } ?? []))
  }

  @discardableResult
  public func updatePlugin(_ plugin: String, scope: Scope = .user, acceptCommand: String? = nil) async throws -> JSONValue {
    try await runJSON(["plugin", "update", plugin, "--json", "--scope", scope.rawValue] + (acceptCommand.map { ["--accept-command", $0] } ?? []))
  }

  public func uninstallPlugin(_ plugin: String, scope: Scope = .user) async throws {
    _ = try await run(["plugin", "uninstall", plugin, "--scope", scope.rawValue])
  }

  public func setPluginEnabled(_ plugin: String, enabled: Bool, scope: Scope = .user) async throws {
    _ = try await run(["plugin", enabled ? "enable" : "disable", plugin, "--scope", scope.rawValue])
  }

  public func marketplaces() async throws -> [Marketplace] {
    try await runJSON(["plugin", "marketplace", "list", "--json"]).decode([Marketplace].self)
  }

  /// `source` is a URL, a local path, or a GitHub `owner/repo`.
  public func addMarketplace(_ source: String) async throws {
    _ = try await run(["plugin", "marketplace", "add", source])
  }

  public func removeMarketplace(_ name: String) async throws {
    _ = try await run(["plugin", "marketplace", "remove", name])
  }

  /// Nil updates every marketplace.
  public func updateMarketplace(_ name: String? = nil) async throws {
    _ = try await run(["plugin", "marketplace", "update"] + (name.map { [$0] } ?? []))
  }

  // MARK: - Side queries

  /// Asks `model` one question headlessly with no tools, MCP servers, settings, slash commands or saved session, and decodes
  /// its answer, which the CLI holds to `schema`, a JSON Schema object. Runs in an empty folder so no project CLAUDE.md loads;
  /// `workingDirectory` is not used.
  public func query<Answer: Decodable>(_ prompt: String, system: String, schema: JSONValue, as type: Answer.Type, model: String = "haiku") async throws -> Answer {
    let folder = FileManager.default.temporaryDirectory.appending(path: "ClaudeEngineQuery", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let schemaText = String(decoding: try schema.encoded(), as: UTF8.self)
    let arguments = ["-p", "--model", model, "--tools", "", "--output-format", "json", "--json-schema", schemaText, "--no-session-persistence", "--strict-mcp-config", "--disable-slash-commands", "--setting-sources", "", "--system-prompt", system]
    let output = try await runCommand(installation.executable, arguments, in: folder, environment: ["PATH": installation.searchPath], input: prompt)
    let result: JSONValue

    do {
      result = try JSONValue(parsing: Data(output.utf8))
    } catch {
      throw EngineError.invalidResponse("claude -p: \(error)")
    }

    guard result["is_error"] != true, let answer = result["structured_output"], answer != .null else {
      throw EngineError.invalidResponse("claude -p: \(result["result"]?.string ?? result["subtype"]?.string ?? "no structured output")")
    }

    return try answer.decode(type)
  }

  // MARK: - Background sessions

  /// Sessions `claude agents` lists. `includeCompleted` adds finished background sessions.
  public func backgroundSessions(includeCompleted: Bool = false, under directory: URL? = nil) async throws -> [BackgroundSession] {
    var arguments = ["agents", "--json"]
    if includeCompleted { arguments.append("--all") }
    if let directory { arguments += ["--cwd", directory.path] }
    return try await runJSON(arguments).decode([BackgroundSession].self)
  }

  /// Starts `claude --bg` in `workingDirectory`, which must be a trusted folder, and returns the short id.
  public func startBackgroundSession(_ prompt: String, arguments: [String] = []) async throws -> String {
    let output = try await run(["--bg"] + arguments + ["--", prompt])
    guard let range = output.range(of: #"backgrounded · ([0-9a-f]+)"#, options: .regularExpression) else { throw EngineError.invalidResponse("claude --bg: \(output)") }
    return String(output[range].split(separator: " ").last ?? "")
  }

  /// Recent terminal output, with ANSI escapes, for a terminal view.
  public func backgroundLogs(_ id: String) async throws -> String {
    try await run(["logs", id])
  }

  /// Stops the session and keeps its conversation.
  public func stopBackgroundSession(_ id: String) async throws {
    _ = try await run(["stop", id])
  }

  public func respawnBackgroundSession(_ id: String) async throws {
    _ = try await run(["respawn", id])
  }

  /// Removes a stopped session when that is safe.
  public func removeBackgroundSession(_ id: String) async throws {
    _ = try await run(["rm", id])
  }

  // MARK: - MCP servers

  /// Saves a server config, such as `["type": "http", "url": "https://..."]`.
  public func addMcpServer(_ name: String, config: JSONValue, scope: Scope = .local) async throws {
    _ = try await run(["mcp", "add-json", "--scope", scope.rawValue, name, String(decoding: try config.encoded(), as: UTF8.self)])
  }

  public func removeMcpServer(_ name: String, scope: Scope = .local) async throws {
    _ = try await run(["mcp", "remove", "--scope", scope.rawValue, name])
  }

  /// Runs the OAuth flow in the default browser and returns once it finishes.
  public func loginMcpServer(_ name: String) async throws {
    _ = try await run(["mcp", "login", name])
  }

  public func logoutMcpServer(_ name: String) async throws {
    _ = try await run(["mcp", "logout", name])
  }
}

public struct PluginCatalog: Sendable, Decodable {
  public struct Installed: Sendable, Decodable, Hashable {
    /// `name@marketplace`.
    public let id: String
    public let version: String?
    public let scope: String
    public let enabled: Bool
    public let installPath: String?
    public let lastUpdated: String?
  }

  public struct Available: Sendable, Decodable, Hashable {
    public let pluginId: String
    public let name: String
    public let description: String?
    public let marketplaceName: String
    public let version: String?
  }

  public let installed: [Installed]
  public let available: [Available]
  public internal(set) var raw: JSONValue = .null

  private enum CodingKeys: String, CodingKey {
    case installed, available
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    installed = try container.decodeIfPresent([Installed].self, forKey: .installed) ?? []
    available = try container.decodeIfPresent([Available].self, forKey: .available) ?? []
  }
}

public struct BackgroundSession: Sendable, Decodable, Hashable {
  /// Short id for attach, logs and stop. Interactive sessions have none.
  public let id: String?
  /// Full session id, usable as `SessionOptions.resume`.
  public let sessionId: String
  public let cwd: String
  /// background or interactive.
  public let kind: String
  public let name: String?
  public let pid: Int?
  /// Such as busy or idle.
  public let status: String?
  /// Such as running, done or failed.
  public let state: String?
  /// Milliseconds since 1970.
  public let startedAt: Double
}

public struct Marketplace: Sendable, Decodable, Hashable {
  public let name: String
  /// github, git, url or directory.
  public let source: String
  public let repo: String?
  public let url: String?
  public let path: String?
  public let installLocation: String?
}
