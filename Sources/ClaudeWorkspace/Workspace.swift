import ClaudeEngine
import Foundation

/// Every project and session the CLI has on disk, plus what only this app knows about them:
/// subsession links, titles set here, the archived and pinned flags and each session's settings, kept in `records.json`.
/// Subagents are sessions too, filed under the session or agent that started them.
@MainActor @Observable
public final class Workspace {
  /// In no particular order.
  public private(set) var projects: [Project] = []
  /// Transcripts that failed to read on the last `reload`.
  public private(set) var unreadable: [URL] = []
  /// The account's plan limits, as the live session that read them last reported.
  public private(set) var planUsage: PlanUsage?

  @ObservationIgnored public let projectsDirectory: URL
  /// Where every running CLI registers itself as `<pid>.json`.
  @ObservationIgnored public let sessionsDirectory: URL
  @ObservationIgnored public let recordsURL: URL
  /// The Scratch project. Sessions run in any `scratch-<date>-<hex>` folder, such as the desktop app's "This computer" sessions,
  /// file under it, and `start(in:)` given it makes a new such folder inside it.
  @ObservationIgnored public let scratchDirectory: URL
  /// The desktop app's `claude-code-sessions` folder, whose focus times say which sessions were read there.
  @ObservationIgnored public let desktopSessionsDirectory: URL
  /// The CLI live sessions run. Nil finds `claude` on the login shell's PATH.
  @ObservationIgnored public let installation: ClaudeInstallation?
  /// The in-process MCP servers each live session serves to its CLI.
  @ObservationIgnored public var hostServers: @MainActor (Session) -> [HostServer] = { _ in [] }
  /// Added to every session's system prompt.
  @ObservationIgnored public var appendSystemPrompt: String?
  /// Whether launches ask for a suggested next prompt after each turn. Applies from a session's next start or resume.
  @ObservationIgnored public var promptSuggestions = false
  @ObservationIgnored private var sessionsById: [String: Session] = [:]
  @ObservationIgnored private var records: [String: Record] = [:]
  @ObservationIgnored private var desktopSessions = DesktopSessions()
  @ObservationIgnored private var desktopMarks: [String: DesktopMarks] = [:]
  /// Each subagent's parent: the session, or the agent, whose Agent call started it.
  @ObservationIgnored private var agentParents: [String: String] = [:]
  /// When each subagent's transcript or meta last changed, as last read.
  @ObservationIgnored private var agentStamps: [String: Date] = [:]

  private struct Record: Codable {
    var parentId: String?
    var title: String?
    var isArchived = false
    var isPinned = false
    var settings: SessionSettings?
    var readAt: Date?
    var turnEndedAt: Date?
  }

  /// `projectsDirectory` and `sessionsDirectory` default to `projects` and `sessions` in `$CLAUDE_CONFIG_DIR`, or in `~/.claude`.
  public init(recordsDirectory: URL, projectsDirectory: URL? = nil, sessionsDirectory: URL? = nil, desktopSessionsDirectory: URL? = nil, installation: ClaudeInstallation? = nil) {
    let configDirectory = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"].map { URL(filePath: $0) } ?? URL.homeDirectory.appending(path: ".claude")
    self.projectsDirectory = projectsDirectory ?? configDirectory.appending(path: "projects")
    self.sessionsDirectory = sessionsDirectory ?? configDirectory.appending(path: "sessions")
    self.recordsURL = recordsDirectory.appending(path: "records.json")
    self.scratchDirectory = recordsDirectory.appending(path: "Scratch", directoryHint: .isDirectory).standardizedFileURL
    self.desktopSessionsDirectory = desktopSessionsDirectory ?? URL.applicationSupportDirectory.appending(path: "Claude/claude-code-sessions")
    self.installation = installation
  }

  public func session(_ id: String) -> Session? { sessionsById[id] }

  /// Rescans the transcripts and reloads `records.json`. Session objects keep their identity across reloads.
  public func reload() async throws {
    records = FileManager.default.fileExists(atPath: recordsURL.path) ? try JSONDecoder().decode([String: Record].self, from: Data(contentsOf: recordsURL)) : [:]
    let known = Set(sessionsById.keys)
    let (summaries, agents, unreadable, onDisk) = try await Self.scan(projectsDirectory)
    self.unreadable = unreadable
    // `readOwners` can add a session whose transcript appeared after the scan listed the folders; it stays, with its record.
    let added = Set(sessionsById.keys).subtracting(known)

    var seen = Set<String>()

    for summary in summaries {
      seen.insert(summary.id)
      apply(summary)
    }

    for found in agents {
      seen.insert(found.summary.id)
      apply(found)
    }

    // A session started here has no transcript until its first turn, so live ones stay until `close` drops them.
    sessionsById = sessionsById.filter { seen.contains($0.key) || added.contains($0.key) || $0.value.live != nil }

    // A session that was given settings and then never ran, in an app that quit without closing it, left a record and no transcript.
    let kept = records.filter { onDisk.contains($0.key) || seen.contains($0.key) || added.contains($0.key) || sessionsById[$0.key]?.live != nil }

    if kept.count < records.count {
      records = kept
      try save()
    }

    rebuild()
  }

  private func apply(_ summary: TranscriptSummary) {
    let session = sessionsById[summary.id] ?? Session(id: summary.id, workingDirectory: summary.workingDirectory, updatedAt: summary.updatedAt)
    session.transcriptFile = summary.file
    session.workingDirectory = summary.workingDirectory
    session.gitBranch = summary.gitBranch
    session.createdAt = summary.createdAt
    session.updatedAt = summary.updatedAt
    session.customTitle = summary.customTitle
    session.lastPrompt = summary.lastPrompt
    session.closing = summary.closing
    session.desktop = desktopMarks[summary.id]
    sessionsById[summary.id] = session
  }

  private func apply(_ found: AgentSummary) {
    apply(found.summary)
    let session = sessionsById[found.summary.id]
    session?.agent = found.agent
    session?.customTitle = found.description
    agentParents[found.summary.id] = found.parentId
    agentStamps[found.summary.id] = found.stamp
  }

  /// Starts a new session in `directory`, as a subsession of `parent` when given, with `settings` as its first picks.
  public func start(in directory: URL, parent: Session? = nil, settings: SessionSettings = SessionSettings(), configure: (inout SessionOptions) -> Void = { _ in }) async throws -> Session {
    var directory = directory

    if directory.standardizedFileURL == scratchDirectory {
      let date = Date.now.formatted(.iso8601.year().month().day().dateSeparator(.dash))
      directory = scratchDirectory.appending(path: "scratch-\(date)-\(UUID().uuidString.lowercased().prefix(6))", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    let session = Session(id: UUID().uuidString.lowercased(), workingDirectory: directory, updatedAt: .now)
    session.createdAt = .now
    session.settings = settings
    var options = launchOptions(for: session, configure)
    options.sessionId = session.id

    if parent != nil || settings != SessionSettings() {
      records[session.id] = Record(parentId: parent?.id, settings: settings)

      do {
        try save()
      } catch {
        records[session.id] = nil
        throw error
      }
    }

    session.live = makeLive(options, session)
    session.historyLoad = Task {}
    sessionsById[session.id] = session
    rebuild()

    do {
      try await session.live?.start()
    } catch {
      try? forget(session)
      throw error
    }

    return session
  }

  /// Starts a new session holding `source`'s conversation up to and including the message `messageId`, with that history read.
  public func fork(_ source: Session, at messageId: String, configure: (inout SessionOptions) -> Void = { _ in }) async throws -> Session {
    guard let file = source.transcriptFile else { throw EngineError.forkPointMissing(messageId: messageId) }

    let history = try await Self.history(of: file, through: messageId)
    let session = try await start(in: source.workingDirectory, settings: source.settings) {
      configure(&$0)
      $0.resume = source.id
      $0.forkSession = true
      $0.resumeSessionAt = messageId
    }
    session.transcript = history
    session.live?.seedTasks()
    return session
  }

  /// Closes the session's process. A session that never ran a turn has nothing on disk,
  /// so it also leaves the workspace and `records.json`, and the empty folder `start` made for it in Scratch goes too.
  public func close(_ session: Session) async throws {
    let neverRan = session.transcriptFile == nil && session.transcript.turns.isEmpty
    let forgotten = Result { if neverRan { try forget(session) } }
    await session.live?.close()

    let folder = session.workingDirectory.standardizedFileURL

    if neverRan, folder.deletingLastPathComponent() == scratchDirectory, (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
      try? FileManager.default.removeItem(at: folder)
    }

    try forgotten.get()
  }

  /// Moves everything in the session's folder into `folder`, and its transcript with it, so the session files under `folder` from now on.
  /// Refuses, moving nothing, when `folder` already has an item named as one of the session's. A running process closes first, and the
  /// next send resumes the session in `folder`. The emptied folder and transcript directory are removed.
  public func move(_ session: Session, to folder: URL) async throws {
    if let owner = session.owner { throw EngineError.openElsewhere(pid: owner.pid) }

    let files = FileManager.default
    // The CLI writes the real path, as the file system spells it, as `cwd` and names the transcript directory after it.
    let sourcePath = Self.realPath(session.workingDirectory)
    let destinationPath = Self.realPath(folder)
    let source = URL(filePath: sourcePath, directoryHint: .isDirectory)
    let destination = URL(filePath: destinationPath, directoryHint: .isDirectory)

    // The source folder is removed at the end, which would take a destination inside it along.
    guard destinationPath != sourcePath, !destinationPath.hasPrefix(sourcePath + "/") else { throw CocoaError(.fileWriteInvalidFileName, userInfo: [NSFilePathErrorKey: destinationPath]) }

    let items = try files.contentsOfDirectory(at: source, includingPropertiesForKeys: nil).filter { $0.lastPathComponent != ".DS_Store" }

    if let taken = items.first(where: { files.fileExists(atPath: destination.appending(path: $0.lastPathComponent).path) }) {
      throw EngineError.nameTaken(name: taken.lastPathComponent, folder: destination)
    }

    await session.live?.close()

    for item in items { try files.moveItem(at: item, to: destination.appending(path: item.lastPathComponent)) }

    let oldDirectory = session.transcriptFile?.deletingLastPathComponent() ?? projectsDirectory.appending(path: Self.transcriptFolderName(sourcePath))
    let transcript = oldDirectory.appending(path: "\(session.id).jsonl")
    var moved: URL?

    if files.fileExists(atPath: transcript.path) {
      let newDirectory = projectsDirectory.appending(path: Self.transcriptFolderName(destinationPath))
      try files.createDirectory(at: newDirectory, withIntermediateDirectories: true)

      for item in [transcript, oldDirectory.appending(path: session.id)] where files.fileExists(atPath: item.path) {
        try files.moveItem(at: item, to: newDirectory.appending(path: item.lastPathComponent))
      }

      let file = newDirectory.appending(path: transcript.lastPathComponent)
      let agents = (try? files.contentsOfDirectory(at: newDirectory.appending(path: "\(session.id)/subagents"), includingPropertiesForKeys: nil)) ?? []
      // `TranscriptSummary` files a session under the first `cwd` it reads. Text quoted inside a message has its quotes escaped, so it never matches.
      let encoder = JSONEncoder()
      encoder.outputFormatting = .withoutEscapingSlashes
      let old = Data(#""cwd":"#.utf8) + (try encoder.encode(sourcePath)).dropLast()
      let new = Data(#""cwd":"#.utf8) + (try encoder.encode(destinationPath)).dropLast()

      for jsonl in [file] + agents.filter({ $0.pathExtension == "jsonl" }) {
        try Data(contentsOf: jsonl).replacing(old, with: new).write(to: jsonl, options: .atomic)
      }

      moved = file
    }

    session.workingDirectory = destination
    session.transcriptFile = moved
    session.historyReader = nil
    session.summaryStamp = nil
    rebuild()

    // Only a .DS_Store is left in it.
    try? files.removeItem(at: source)

    // The CLI makes an empty `memory` folder in every transcript directory.
    let leftovers = files.enumerator(at: oldDirectory, includingPropertiesForKeys: [.isDirectoryKey])?.compactMap { $0 as? URL } ?? []

    if leftovers.allSatisfy({ (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }) { try? files.removeItem(at: oldDirectory) }
  }

  /// `URL.resolvingSymlinksInPath` drops `/private` from `/private/var`, which the CLI keeps, and `URL.path` decomposes accents the
  /// file system may store composed.
  private static func realPath(_ url: URL) -> String {
    guard let resolved = url.withUnsafeFileSystemRepresentation({ $0.flatMap { realpath($0, nil) } }) else { return url.standardizedFileURL.path }
    defer { free(resolved) }

    return String(cString: resolved)
  }

  /// The folder under `projectsDirectory` the CLI keeps a working directory's transcripts in: each UTF-16 unit of the path but an ASCII
  /// letter or digit becomes `-`, and a name over 200 units is cut there and ends in a hash of the path.
  static func transcriptFolderName(_ path: String) -> String {
    let units = path.utf16.map { unit in (48...57).contains(unit) || (65...90).contains(unit) || (97...122).contains(unit) ? unit : 45 }
    guard units.count > 200 else { return String(decoding: units, as: UTF16.self) }

    let hash = path.utf16.reduce(Int32(0)) { hash, unit in (hash << 5) &- hash &+ Int32(unit) }
    return String(decoding: units.prefix(200), as: UTF16.self) + "-" + String(Int64(hash).magnitude, radix: 36)
  }

  /// Resumes a session's conversation in a new process, unless one is already running. A session another process has open is refused.
  @discardableResult
  public func open(_ session: Session, configure: (inout SessionOptions) -> Void = { _ in }) async throws -> LiveSession {
    if let opening = session.opening { return try await opening.value }
    if let live = session.live, live.isRunning { return live }

    if let owner = session.owner { throw EngineError.openElsewhere(pid: owner.pid) }

    var options = launchOptions(for: session, configure)
    options.resume = session.id

    let opening = Task {
      try await loadHistory(session)

      if let owner = session.owner { throw EngineError.openElsewhere(pid: owner.pid) }

      let live = makeLive(options, session)
      session.live = live

      do {
        try await live.start()
        session.historyReader = nil
        return live
      } catch {
        await live.close()
        if session.live === live { session.live = nil }
        throw error
      }
    }
    session.opening = opening
    defer { session.opening = nil }

    return try await opening.value
  }

  /// Reads the session's transcript from disk the first time it is called. `open` calls it before resuming.
  /// A caller that comes while the read is in flight waits for it, so a later read never replaces turns added since.
  public func loadHistory(_ session: Session) async throws {
    if let load = session.historyLoad { return try await load.value }

    // A subagent's transcript is its part of its parent's, which keeps it current from then on.
    if let agent = session.agent, let parent = session.parent {
      try await loadHistory(parent)
      guard session.historyLoad == nil else { return }

      session.historyLoad = Task {}
      session.unloadedHistory = nil
      session.transcript = parent.transcript.agentTranscript(agent.toolUseId) ?? Transcript()
      return
    }

    guard let file = session.transcriptFile else { return }

    try await read(session, from: file).value
  }

  /// Drops the decoded history of a conversation that is off screen and can be loaded from disk again.
  public func releaseHistory(_ session: Session) async {
    guard !Task.isCancelled else { return }

    session.releasesHistory = true
    await releaseHiddenHistory(session)
  }

  public func retainHistory(_ session: Session) {
    session.releasesHistory = false
  }

  private func releaseHiddenHistory(_ session: Session) async {
    // A subagent on screen reads its parent's transcript.
    guard session.releasesHistory, session.live?.isRunning != true, session.opening == nil, !session.children.contains(where: { $0.agent != nil && $0.historyLoad != nil }) else { return }

    if session.transcriptFile == nil, !session.transcript.turns.isEmpty,
       let summary = await Self.summaries(of: [session.id], in: projectsDirectory).first,
       !Task.isCancelled, session.releasesHistory, session.live?.isRunning != true, session.opening == nil {
      apply(summary)
    }

    guard !Task.isCancelled, session.releasesHistory, session.transcriptFile != nil, session.live?.isRunning != true, session.opening == nil else { return }

    session.historyLoad?.cancel()
    session.historyLoad = nil
    session.historyReader = nil
    session.historyGeneration += 1

    if !session.transcript.turns.isEmpty {
      session.unloadedHistory = (session.firstPrompt, session.lastTurnStatus, session.lastTurnStartedAt)
    }

    session.transcript = Transcript()

    if session.agent != nil, let parent = session.parent { await releaseHiddenHistory(parent) }
  }

  /// Adds the sessions other processes started since the last scan, marks the sessions another process has open,
  /// and re-reads the history of each one already read here whose transcript changed, or whose process went idle, busy or away.
  /// Call it when a file in `sessionsDirectory` or `projectsDirectory` changes, or a registered process exits.
  public func readOwners() async {
    let owners = await Self.owners(in: sessionsDirectory)
    let missingFiles = owners.keys.filter { sessionsById[$0]?.transcriptFile == nil && sessionsById[$0]?.live?.isRunning != true }

    // A new session has no transcript until its first message, so it is looked for again on each call until one appears.
    if !missingFiles.isEmpty {
      let summaries = await Self.summaries(of: missingFiles, in: projectsDirectory).filter {
        sessionsById[$0.id]?.transcriptFile == nil && sessionsById[$0.id]?.live?.isRunning != true
      }

      if !summaries.isEmpty {
        summaries.forEach(apply)
        rebuild()
      }
    }

    for session in sessionsById.values {
      let wasOwned = session.owner != nil
      // This app's own processes register too.
      let owner = session.live?.isRunning == true ? nil : owners[session.id]

      if session.owner != owner { session.owner = owner }

      guard owner != nil || wasOwned, let file = session.transcriptFile else { continue }

      // A session not read here still follows the other process's activity and renames, which its row and the Updated filter show.
      guard let load = session.historyLoad else {
        let stamp = Self.stamp(file, of: session)

        if stamp != session.summaryStamp, let summary = await Self.summary(of: file) {
          session.summaryStamp = stamp
          apply(summary)
        }

        continue
      }

      // A read still in flight finishes first, so two reads never race.
      let generation = session.historyGeneration
      _ = try? await load.value

      guard session.historyGeneration == generation, session.live?.isRunning != true else { continue }

      _ = try? await read(session, from: file).value

      // The other process can rename the session while it runs.
      let stamp = Self.stamp(file, of: session)

      if stamp != session.summaryStamp, let summary = await Self.summary(of: file) {
        session.summaryStamp = stamp
        apply(summary)
      }
    }

    await readAgents()
  }

  /// Adds the subagents that sessions with a process started since the last read, and re-reads the ones that changed.
  private func readAgents() async {
    // A process this app ran counts after it exits, since the CLI marks its last agents finished as it goes.
    let active = sessionsById.values.filter { $0.agent == nil && ($0.live != nil || $0.owner != nil) }.map(\.id)
    guard !active.isEmpty else { return }

    let found = await Self.agents(of: active, in: projectsDirectory, unchanged: agentStamps)
    guard !found.isEmpty else { return }

    for agent in found { apply(agent) }

    rebuild()
  }

  /// Reads when each session's last turn ended in the desktop app and whether it was on screen since.
  public func readDesktop() async {
    let (marks, reader) = await Self.readDesktop(desktopSessions, desktopSessionsDirectory)
    desktopSessions = reader
    desktopMarks = marks

    var parentsChanged = false

    for session in sessionsById.values where session.desktop != marks[session.id] {
      parentsChanged = parentsChanged || session.desktop?.parentId != marks[session.id]?.parentId
      session.desktop = marks[session.id]
    }

    if parentsChanged { rebuild() }
  }

  @concurrent
  private static func readDesktop(_ reader: DesktopSessions, _ directory: URL) async -> ([String: DesktopMarks], DesktopSessions) {
    var reader = reader
    let marks = reader.read(directory)
    return (marks, reader)
  }

  /// Records that the session is on screen now. Saves only when it was unread.
  public func markRead(_ session: Session) throws {
    guard session.isUnread else { return }

    session.readAt = .now
    records[session.id, default: Record()].readAt = session.readAt
    try save()
  }

  /// Reads the transcript into the session, leaving its last turn open while another process is busy with it.
  private func read(_ session: Session, from file: URL) -> Task<Void, any Error> {
    let isOpen = session.owner?.isBusy == true
    let isOwned = session.owner != nil
    let generation = session.historyGeneration
    let reader = session.historyReader ?? TranscriptHistoryReader()
    let previous = session.historyLoad
    let load = Task {
      do {
        let (transcript, reader) = try await Self.readHistory(reader, file, leavesLastTurnOpen: isOpen, keepsAgentsActive: isOwned)
        guard !Task.isCancelled, session.historyGeneration == generation else { return }

        session.historyReader = reader

        if let transcript {
          session.unloadedHistory = nil
          session.transcript = transcript
        }
      } catch {
        if session.historyGeneration == generation { session.historyLoad = previous }
        throw error
      }
    }

    session.historyLoad = load
    return load
  }

  private static func stamp(_ file: URL, of session: Session) -> HistoryStamp {
    let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
    return HistoryStamp(modified: attributes?[.modificationDate] as? Date, size: (attributes?[.size] as? NSNumber)?.intValue, leavesTurnOpen: session.owner?.isBusy == true, isOwned: session.owner != nil)
  }

  /// Sets the app's title for a session; nil falls back to the CLI's.
  public func rename(_ session: Session, to title: String?) throws {
    records[session.id, default: Record()].title = title
    session.appTitle = title
    try save()
  }

  /// Changes the settings a conversation's next launch passes, for one with no process running.
  public func changeSettings(of session: Session, _ change: (inout SessionSettings) -> Void) throws {
    change(&session.settings)
    records[session.id, default: Record()].settings = session.settings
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
    options.promptSuggestions = promptSuggestions
    options.agentProgressSummaries = true
    configure(&options)
    return options
  }

  private func makeLive(_ options: SessionOptions, _ session: Session) -> LiveSession {
    let live = LiveSession(options: options, session: session, hostServers: hostServers(session), onPlanUsage: { [weak self] in self?.planUsage = $0 }) { [weak self] session in
      // A pick still in flight when `close` forgot a blank session must not bring its record back.
      guard let self, sessionsById[session.id] != nil else { return }

      records[session.id, default: Record()].settings = session.settings
      records[session.id, default: Record()].turnEndedAt = session.turnEndedAt
      try save()
    }

    live.onExit = { [weak self] session in
      Task { await self?.releaseHiddenHistory(session) }
    }
    return live
  }

  private func forget(_ session: Session) throws {
    sessionsById[session.id] = nil
    rebuild()
    if records.removeValue(forKey: session.id) != nil { try save() }
  }

  /// Files every session under its project, applies records and links subsessions to their parents.
  private func rebuild() {
    let existing = Dictionary(uniqueKeysWithValues: projects.map { ($0.path, $0) })
    let parentIds = sessionsById.compactMapValues { records[$0.id]?.parentId ?? $0.desktop?.parentId ?? agentParents[$0.id] }
    var grouped: [URL: [Session]] = [:]
    var children: [String: [Session]] = [:]

    for session in sessionsById.values {
      let record = records[session.id]
      session.appTitle = record?.title
      session.isArchived = record?.isArchived ?? false
      session.isPinned = record?.isPinned ?? false
      session.settings = record?.settings ?? SessionSettings()
      session.readAt = record?.readAt
      session.turnEndedAt = record?.turnEndedAt
      session.parent = nil

      if let parentId = parentIds[session.id], let parent = sessionsById[parentId] {
        var seen = Set<String>()
        var ancestor: String? = parentId

        while let id = ancestor, id != session.id, seen.insert(id).inserted { ancestor = parentIds[id] }

        if ancestor != session.id {
          session.parent = parent
          children[parentId, default: []].append(session)
        }
      }

      let worktree = Self.worktree(of: session.workingDirectory)
      session.worktree = worktree?.name
      let isScratch = session.workingDirectory.pathComponents.contains { $0.wholeMatch(of: Self.scratchName) != nil }
      grouped[isScratch ? scratchDirectory : worktree?.project ?? session.workingDirectory.standardizedFileURL, default: []].append(session)
    }

    for session in sessionsById.values {
      session.children = children[session.id] ?? []
    }

    projects = grouped.map { path, sessions in
      let project = existing[path] ?? Project(path: path, isScratch: path == scratchDirectory)
      project.sessions = sessions
      for session in sessions { session.project = project }
      return project
    }
  }

  private func save() throws {
    try FileManager.default.createDirectory(at: recordsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(records).write(to: recordsURL, options: .atomic)
  }

  /// The folder name the desktop app gives a session started on "This computer": `scratch-2026-11-26-0b4522`.
  private static let scratchName = /scratch-\d{4}-\d{2}-\d{2}-[0-9a-f]{6}/

  /// Splits `<project>/.claude/worktrees/<name>[/...]` into the project and the worktree name.
  private static func worktree(of directory: URL) -> (project: URL, name: String)? {
    let components = directory.standardizedFileURL.pathComponents
    guard let index = components.firstIndex(of: ".claude"), index + 2 < components.count, components[index + 1] == "worktrees" else { return nil }
    return (URL(filePath: NSString.path(withComponents: Array(components[..<index])), directoryHint: .isDirectory), components[index + 2])
  }

  @concurrent
  private static func readHistory(_ reader: TranscriptHistoryReader, _ file: URL, leavesLastTurnOpen: Bool, keepsAgentsActive: Bool) async throws -> (Transcript?, TranscriptHistoryReader) {
    var reader = reader
    let transcript = try reader.read(file, leavesLastTurnOpen: leavesLastTurnOpen, keepsAgentsActive: keepsAgentsActive)
    return (transcript, reader)
  }

  @concurrent
  private static func history(of file: URL, through messageId: String) async throws -> Transcript { try TranscriptHistoryReader.read(file, through: messageId) }

  @concurrent
  private static func summary(of file: URL) async -> TranscriptSummary? { try? TranscriptSummary.read(file) }

  /// The sessions running CLIs have registered, by session id. A process that crashed leaves its file behind, so only live pids count.
  @concurrent
  private static func owners(in directory: URL) async -> [String: SessionOwner] {
    struct Entry: Decodable {
      let pid: Int32
      let sessionId: String
      let status: String?
      let entrypoint: String?
      /// Milliseconds since 1970.
      let startedAt: Double?
    }

    let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    var owners: [String: SessionOwner] = [:]

    for file in files where file.pathExtension == "json" {
      guard let entry = try? JSONDecoder().decode(Entry.self, from: Data(contentsOf: file)), kill(entry.pid, 0) == 0 || errno == EPERM else { continue }

      // A crashed CLI's file outlives it, and its pid can later go to an unrelated process, which started after the CLI registered.
      if let registered = entry.startedAt, let started = startTime(of: entry.pid), started.timeIntervalSince1970 * 1000 > registered + 2000 { continue }

      owners[entry.sessionId] = SessionOwner(pid: entry.pid, status: entry.status ?? "idle", entrypoint: entry.entrypoint)
    }

    return owners
  }

  /// When the process with `pid` started, or nil when it cannot be read.
  private nonisolated static func startTime(of pid: Int32) -> Date? {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }

    let start = info.kp_proc.p_un.__p_starttime
    return Date(timeIntervalSince1970: Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000)
  }

  /// The summaries of the given sessions' transcripts, for those that have one yet.
  @concurrent
  private static func summaries(of ids: [String], in directory: URL) async -> [TranscriptSummary] {
    let folders = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    return ids.compactMap { id in folders.lazy.map { $0.appending(path: "\(id).jsonl") }.first { FileManager.default.fileExists(atPath: $0.path) } }.compactMap { try? TranscriptSummary.read($0) }
  }

  @concurrent
  /// The subagents of the sessions `ids` whose transcript or meta changed since the dates in `unchanged`.
  private static func agents(of ids: [String], in directory: URL, unchanged: [String: Date]) async -> [AgentSummary] {
    let folders = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    return ids.flatMap { id in folders.flatMap { AgentSummary.read(of: id, in: $0, unchanged: unchanged) } }
  }

  @concurrent
  /// The readable transcripts, their subagents, the ones that failed to read, and the id of every transcript file, readable or not.
  private static func scan(_ directory: URL) async throws -> ([TranscriptSummary], [AgentSummary], [URL], Set<String>) {
    let files = FileManager.default
    let transcripts = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).flatMap { folder in
      ((try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "jsonl" }
    }

    return await withTaskGroup(of: (URL, Result<TranscriptSummary?, any Error>, [AgentSummary]).self) { group in
      var summaries: [TranscriptSummary] = []
      var agents: [AgentSummary] = []
      var unreadable: [URL] = []

      for file in transcripts {
        group.addTask {
          let agents = AgentSummary.read(of: file.deletingPathExtension().lastPathComponent, in: file.deletingLastPathComponent(), unchanged: [:])
          return (file, Result { try TranscriptSummary.read(file) }, agents)
        }
      }

      for await (file, result, found) in group {
        agents += found

        switch result {
        case .success(let summary): if let summary { summaries.append(summary) }
        case .failure: unreadable.append(file)
        }
      }

      return (summaries, agents, unreadable, Set(transcripts.map { $0.deletingPathExtension().lastPathComponent }))
    }
  }
}
