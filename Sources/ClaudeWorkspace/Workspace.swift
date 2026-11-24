import ClaudeEngine
import Foundation

/// Every project and session the CLI has on disk, plus what only this app knows about them:
/// subsession links, titles set here, the archived and pinned flags and each session's settings, kept in `records.json`.
@MainActor @Observable
public final class Workspace {
  /// Most recently active first.
  public private(set) var projects: [Project] = []
  /// Transcripts that failed to read on the last `reload`.
  public private(set) var unreadable: [URL] = []

  @ObservationIgnored public let projectsDirectory: URL
  @ObservationIgnored public let recordsURL: URL
  /// The CLI live sessions run. Nil finds `claude` on the login shell's PATH.
  @ObservationIgnored public let installation: ClaudeInstallation?
  /// The in-process MCP servers each live session serves to its CLI.
  @ObservationIgnored public var hostServers: @MainActor (Session) -> [HostServer] = { _ in [] }
  /// Added to every session's system prompt.
  @ObservationIgnored public var appendSystemPrompt: String?
  @ObservationIgnored private var sessionsById: [String: Session] = [:]
  @ObservationIgnored private var records: [String: Record] = [:]

  private struct Record: Codable {
    var parentId: String?
    var title: String?
    var isArchived = false
    var isPinned = false
    var settings: SessionSettings?
  }

  /// `projectsDirectory` defaults to `$CLAUDE_CONFIG_DIR/projects`, or `~/.claude/projects`.
  public init(recordsDirectory: URL, projectsDirectory: URL? = nil, installation: ClaudeInstallation? = nil) {
    let configDirectory = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"].map { URL(filePath: $0) } ?? URL.homeDirectory.appending(path: ".claude")
    self.projectsDirectory = projectsDirectory ?? configDirectory.appending(path: "projects")
    self.recordsURL = recordsDirectory.appending(path: "records.json")
    self.installation = installation
  }

  public func session(_ id: String) -> Session? { sessionsById[id] }

  /// Rescans the transcripts and reloads `records.json`. Session objects keep their identity across reloads.
  public func reload() async throws {
    records = FileManager.default.fileExists(atPath: recordsURL.path) ? try JSONDecoder().decode([String: Record].self, from: Data(contentsOf: recordsURL)) : [:]
    let (summaries, unreadable, onDisk) = try await Self.scan(projectsDirectory)
    self.unreadable = unreadable

    var seen = Set<String>()

    for summary in summaries {
      seen.insert(summary.id)
      let session = sessionsById[summary.id] ?? Session(id: summary.id, workingDirectory: summary.workingDirectory, updatedAt: summary.updatedAt)
      session.transcriptFile = summary.file
      session.workingDirectory = summary.workingDirectory
      session.gitBranch = summary.gitBranch
      session.createdAt = summary.createdAt
      session.updatedAt = summary.updatedAt
      session.customTitle = summary.customTitle
      session.lastPrompt = summary.lastPrompt
      sessionsById[summary.id] = session
    }

    // A session started here has no transcript until its first turn, so live ones stay until `close` drops them.
    sessionsById = sessionsById.filter { seen.contains($0.key) || $0.value.live != nil }

    // A session that was given settings and then never ran, in an app that quit without closing it, left a record and no transcript.
    let kept = records.filter { onDisk.contains($0.key) || sessionsById[$0.key]?.live != nil }

    if kept.count < records.count {
      records = kept
      try save()
    }

    rebuild()
  }

  /// Starts a new session in `directory`, as a subsession of `parent` when given, with `settings` as its first picks.
  public func start(in directory: URL, parent: Session? = nil, settings: SessionSettings = SessionSettings(), configure: (inout SessionOptions) -> Void = { _ in }) async throws -> Session {
    let session = Session(id: UUID().uuidString.lowercased(), workingDirectory: directory, updatedAt: .now)
    session.createdAt = .now
    session.settings = settings
    var options = launchOptions(for: session, configure)
    options.sessionId = session.id
    session.live = makeLive(options, session)
    session.historyLoad = Task {}
    sessionsById[session.id] = session

    if parent != nil || settings != SessionSettings() {
      records[session.id] = Record(parentId: parent?.id, settings: settings)
      try save()
    }

    rebuild()

    do {
      try await session.live?.start()
    } catch {
      try? forget(session)
      throw error
    }

    return session
  }

  /// Closes the session's process. A session that never ran a turn has nothing on disk,
  /// so it also leaves the workspace and `records.json`.
  public func close(_ session: Session) async throws {
    let neverRan = session.transcriptFile == nil && session.transcript.turns.isEmpty
    let forgotten = Result { if neverRan { try forget(session) } }
    await session.live?.close()
    try forgotten.get()
  }

  /// Resumes a session's conversation in a new process, unless one is already running.
  @discardableResult
  public func open(_ session: Session, configure: (inout SessionOptions) -> Void = { _ in }) async throws -> LiveSession {
    if let live = session.live, live.isRunning { return live }
    try await loadHistory(session)

    var options = launchOptions(for: session, configure)
    options.resume = session.id

    let live = makeLive(options, session)
    session.live = live
    try await live.start()
    return live
  }

  /// Reads the session's transcript from disk the first time it is called. `open` calls it before resuming.
  /// A caller that comes while the read is in flight waits for it, so a later read never replaces turns added since.
  public func loadHistory(_ session: Session) async throws {
    if let load = session.historyLoad { return try await load.value }

    guard let file = session.transcriptFile else { return }

    let load = Task { session.transcript = try await Self.readHistory(file) }
    session.historyLoad = load

    do {
      try await load.value
    } catch {
      // A failed read can be tried again.
      session.historyLoad = nil
      throw error
    }
  }

  /// Sets the app's title for a session; nil falls back to the CLI's.
  public func rename(_ session: Session, to title: String?) throws {
    records[session.id, default: Record()].title = title
    session.appTitle = title
    try save()
  }

  public func setArchived(_ session: Session, _ isArchived: Bool) throws {
    records[session.id, default: Record()].isArchived = isArchived
    session.isArchived = isArchived
    try save()
  }

  public func setPinned(_ session: Session, _ isPinned: Bool) throws {
    records[session.id, default: Record()].isPinned = isPinned
    session.isPinned = isPinned
    try save()
  }

  /// `--resume` restores none of the session's settings, so every launch passes them again.
  /// Fast mode has no flag; `LiveSession.start` turns it on.
  private func launchOptions(for session: Session, _ configure: (inout SessionOptions) -> Void) -> SessionOptions {
    var options = SessionOptions(workingDirectory: session.workingDirectory)
    options.installation = installation
    options.replayUserMessages = true
    // The CLI writes `task_summary` and `post_turn_summary` frames only for the desktop app's entrypoint.
    options.environment["CLAUDE_CODE_ENTRYPOINT"] = "claude-desktop"
    options.model = session.settings.model
    options.effort = session.settings.effort
    options.permissionMode = session.settings.permissionMode
    options.appendSystemPrompt = appendSystemPrompt
    configure(&options)
    return options
  }

  private func makeLive(_ options: SessionOptions, _ session: Session) -> LiveSession {
    LiveSession(options: options, session: session, hostServers: hostServers(session)) { [weak self] session in
      // A pick still in flight when `close` forgot a blank session must not bring its record back.
      guard let self, sessionsById[session.id] != nil else { return }

      records[session.id, default: Record()].settings = session.settings
      try save()
    }
  }

  private func forget(_ session: Session) throws {
    sessionsById[session.id] = nil
    rebuild()
    if records.removeValue(forKey: session.id) != nil { try save() }
  }

  /// Files every session under its project, applies records and links subsessions to their parents.
  private func rebuild() {
    let existing = Dictionary(uniqueKeysWithValues: projects.map { ($0.path, $0) })
    var grouped: [URL: [Session]] = [:]

    for session in sessionsById.values {
      let record = records[session.id]
      session.appTitle = record?.title
      session.isArchived = record?.isArchived ?? false
      session.isPinned = record?.isPinned ?? false
      session.settings = record?.settings ?? SessionSettings()
      session.parent = record?.parentId.flatMap { sessionsById[$0] }
      let worktree = Self.worktree(of: session.workingDirectory)
      session.worktree = worktree?.name
      grouped[worktree?.project ?? session.workingDirectory.standardizedFileURL, default: []].append(session)
    }

    for session in sessionsById.values {
      session.children = sessionsById.values.filter { $0.parent === session }.sorted { $0.updatedAt > $1.updatedAt }
    }

    projects = grouped.map { path, sessions in
      let project = existing[path] ?? Project(path: path)
      project.sessions = sessions.sorted { $0.updatedAt > $1.updatedAt }
      for session in sessions { session.project = project }
      return project
    }
    .sorted { ($0.sessions.first?.updatedAt ?? .distantPast) > ($1.sessions.first?.updatedAt ?? .distantPast) }
  }

  private func save() throws {
    try FileManager.default.createDirectory(at: recordsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(records).write(to: recordsURL, options: .atomic)
  }

  /// Splits `<project>/.claude/worktrees/<name>[/...]` into the project and the worktree name.
  private static func worktree(of directory: URL) -> (project: URL, name: String)? {
    let components = directory.standardizedFileURL.pathComponents
    guard let index = components.firstIndex(of: ".claude"), index + 2 < components.count, components[index + 1] == "worktrees" else { return nil }
    return (URL(filePath: NSString.path(withComponents: Array(components[..<index])), directoryHint: .isDirectory), components[index + 2])
  }

  @concurrent
  private static func readHistory(_ file: URL) async throws -> Transcript { try Transcript(contentsOf: file) }

  @concurrent
  /// The readable transcripts, the ones that failed to read, and the id of every transcript file, readable or not.
  private static func scan(_ directory: URL) async throws -> ([TranscriptSummary], [URL], Set<String>) {
    let files = FileManager.default
    let transcripts = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).flatMap { folder in
      ((try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "jsonl" }
    }

    return await withTaskGroup(of: (URL, Result<TranscriptSummary?, any Error>).self) { group in
      var summaries: [TranscriptSummary] = []
      var unreadable: [URL] = []

      for file in transcripts {
        group.addTask { (file, Result { try TranscriptSummary.read(file) }) }
      }

      for await (file, result) in group {
        switch result {
        case .success(let summary): if let summary { summaries.append(summary) }
        case .failure: unreadable.append(file)
        }
      }

      return (summaries, unreadable, Set(transcripts.map { $0.deletingPathExtension().lastPathComponent }))
    }
  }
}
