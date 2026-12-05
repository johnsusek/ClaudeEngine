import Foundation

/// Follows a CLI transcript, keeping the main thread reduced through its last complete line.
/// A replaced or truncated file starts a new checkpoint. A partial line is retried on the next write.
public struct TranscriptHistoryReader: Sendable {
  private struct SubagentMeta: Decodable, Equatable, Sendable {
    let toolUseId: String?
    let spawnDepth: Int?
    let finished: Bool?
  }

  private struct Agent: Sendable {
    var meta: SubagentMeta
    var cursor = HistoryCursor()
    var entries: [Transcript.HistoryEntry] = []
    var tail: [Transcript.HistoryEntry] = []
  }

  private struct MainThread: Sendable {
    var transcript = Transcript()
    var stopped = false
    var waiting: Set<String> = []

    mutating func apply(_ entries: [Transcript.HistoryEntry]) {
      for entry in entries {
        if entry.opensTurn { transcript.endTurn() }

        if let message = entry.message {
          transcript.apply(message)

          if let handback = Handback(origin: message.raw["origin"]) {
            waiting.remove(handback.agentId)
          } else if case .user(let user) = message.kind, let notice = user.content.text.firstMatch(of: /<task-id>([^<]+)<\/task-id>[\s\S]*?<summary>([^<]*)<\/summary>/) {
            if EnglishMarkers.isWaitingOnBackgroundWork(String(notice.2)) {
              waiting.insert(String(notice.1))
            } else {
              waiting.remove(String(notice.1))
            }
          }
        }

        stopped = entry.endsTurn
      }
    }
  }

  private struct Ownership: Equatable, Sendable {
    let leavesLastTurnOpen: Bool
    let keepsAgentsActive: Bool
  }

  private var file: URL?
  private var cursor = HistoryCursor()
  private var main = MainThread()
  private var mainTail: [Transcript.HistoryEntry] = []
  private var agents: [URL: Agent] = [:]
  private var ownership: Ownership?
  private var forkPoint: String?
  private var forkDate: Date?

  public init() {}

  /// The history of `file` up to and including the message `messageId`, which a fork at that message starts with.
  /// The CLI writes a fork's own transcript only with its first prompt.
  public static func read(_ file: URL, through messageId: String) throws -> Transcript {
    var reader = TranscriptHistoryReader()
    reader.forkPoint = messageId
    return try reader.update(file, ownership: Ownership(leavesLastTurnOpen: false, keepsAgentsActive: false)) ?? Transcript()
  }

  /// Returns nil when the files and the owner's state have stayed the same since the last read.
  public mutating func read(_ file: URL, leavesLastTurnOpen: Bool, keepsAgentsActive: Bool) throws -> Transcript? {
    var updated = self.file == file ? self : TranscriptHistoryReader()
    let transcript = try updated.update(file, ownership: Ownership(leavesLastTurnOpen: leavesLastTurnOpen, keepsAgentsActive: keepsAgentsActive))
    self = updated
    return transcript
  }

  private mutating func update(_ file: URL, ownership: Ownership) throws -> Transcript? {
    var changed = self.ownership != ownership

    if let batch = try cursor.read(file, parent: nil) {
      if batch.replacesFile { main = MainThread() }

      if let forkPoint {
        let entries = batch.entries + batch.tail
        guard let end = entries.firstIndex(where: { $0.message?.uuid == forkPoint }) else { throw EngineError.forkPointMissing(messageId: forkPoint) }

        main.apply(Array(entries[...end]))
        forkDate = entries[end].message?.timestamp
      } else {
        main.apply(batch.entries)
        mainTail = batch.tail
      }

      changed = true
    }

    let folder = file.deletingPathExtension().appending(path: "subagents")
    let files = FileManager.default.fileExists(atPath: folder.path)
      ? try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "jsonl" }
      : []
    var fresh: [URL: Agent] = [:]

    for agentFile in files {
      let metaFile = agentFile.deletingPathExtension().appendingPathExtension("meta.json")
      guard let data = try? Data(contentsOf: metaFile), let meta = try? JSONDecoder().decode(SubagentMeta.self, from: data), let parent = meta.toolUseId else { continue }

      var agent = agents[agentFile].flatMap { $0.meta.toolUseId == parent ? $0 : nil } ?? Agent(meta: meta)

      if let batch = try agent.cursor.read(agentFile, parent: parent) {
        if batch.replacesFile { agent.entries = [] }

        agent.entries += batch.entries
        agent.tail = batch.tail
        changed = true
      }

      changed = changed || agent.meta != meta
      agent.meta = meta
      fresh[agentFile] = agent
    }

    changed = changed || Set(fresh.keys) != Set(agents.keys)
    agents = fresh
    self.file = file
    self.ownership = ownership
    guard changed else { return nil }

    var snapshot = main
    snapshot.apply(mainTail)

    if !ownership.leavesLastTurnOpen || snapshot.stopped { snapshot.transcript.endTurn() }

    // Parent Agent calls must be applied before the messages of the agents they started.
    for agent in agents.sorted(by: { left, right in
      let leftDepth = left.value.meta.spawnDepth ?? 0
      let rightDepth = right.value.meta.spawnDepth ?? 0
      return leftDepth == rightDepth ? left.key.path < right.key.path : leftDepth < rightDepth
    }).map(\.value) {
      // A fork holds only the agents its history started, as far as they had come by the fork's message.
      if forkPoint != nil, !snapshot.transcript.tasks.contains(where: { $0.id == agent.meta.toolUseId }) { continue }

      for case let message? in (agent.entries + agent.tail).map(\.message) {
        if let forkDate, let date = message.timestamp, date > forkDate { break }

        snapshot.transcript.apply(message)
      }

      if agent.meta.finished == true, let index = snapshot.transcript.tasks.firstIndex(where: { $0.id == agent.meta.toolUseId }), snapshot.transcript.tasks[index].status.isActive, !snapshot.waiting.contains(snapshot.transcript.tasks[index].taskId ?? "") {
        snapshot.transcript.tasks[index].status = .completed
        snapshot.transcript.tasks[index].settleEnd(at: snapshot.transcript.tasks[index].messages.last?.timestamp)
      }
    }

    if !ownership.leavesLastTurnOpen, !ownership.keepsAgentsActive { snapshot.transcript.stopActiveTasks() }

    return snapshot.transcript
  }
}

/// Byte position and identity of the part of a JSONL file that has been consumed.
private struct HistoryCursor: Sendable {
  struct Batch {
    var entries: [Transcript.HistoryEntry]
    var tail: [Transcript.HistoryEntry]
    var replacesFile: Bool
  }

  private struct Stamp: Equatable, Sendable {
    var device: dev_t
    var inode: ino_t
    var size: UInt64
    var seconds: Int
    var nanoseconds: Int

    init(_ handle: FileHandle) throws {
      var attributes = stat()
      guard fstat(handle.fileDescriptor, &attributes) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

      device = attributes.st_dev
      inode = attributes.st_ino
      size = UInt64(attributes.st_size)
      seconds = attributes.st_mtimespec.tv_sec
      nanoseconds = attributes.st_mtimespec.tv_nsec
    }
  }

  private var stamp: Stamp?
  private var offset: UInt64 = 0
  private var firstLine = 1
  private var marksTurns = false
  private var beginning = Data()
  private var boundary = Data()

  mutating func read(_ file: URL, parent: String?) throws -> Batch? {
    let handle = try FileHandle(forReadingFrom: file)
    defer { try? handle.close() }

    let current = try Stamp(handle)
    guard current != stamp else { return nil }

    var appends = stamp.map { $0.device == current.device && $0.inode == current.inode && $0.size < current.size } == true

    if appends, offset > 0 {
      let head = try handle.read(upToCount: beginning.count)
      try handle.seek(toOffset: offset - UInt64(boundary.count))
      let seam = try handle.read(upToCount: boundary.count)
      appends = head == beginning && seam == boundary
    }

    try handle.seek(toOffset: appends ? offset : 0)
    var data = try handle.read(upToCount: Int(current.size - (appends ? offset : 0))) ?? Data()
    let marker = Data(#""turnPosition":"#.utf8)
    var hasMarkers = (appends && marksTurns) || data.range(of: marker) != nil

    if appends, !marksTurns, hasMarkers, parent == nil {
      appends = false
      try handle.seek(toOffset: 0)
      data = try handle.read(upToCount: Int(current.size)) ?? Data()
      hasMarkers = data.range(of: marker) != nil
    }

    if !appends {
      offset = 0
      firstLine = 1
      beginning = Data(data.prefix(256))
      boundary = Data()
    }

    let lineEnd = data.lastIndex(of: UInt8(ascii: "\n")).map { $0 + 1 } ?? data.startIndex
    let complete = data[..<lineEnd]
    let entries = try Transcript.historyMessages(complete, file: file, firstLine: firstLine, parentToolUseId: parent, marksTurns: hasMarkers)
    let nextLine = firstLine + complete.count(where: { $0 == UInt8(ascii: "\n") })
    // The CLI may be partway through writing the last line. One that is not whole JSON yet is read again with the next append.
    let rest = data[lineEnd...]
    let isPartial = (try? JSONSerialization.jsonObject(with: rest)) == nil && rest.contains { !Character(UnicodeScalar($0)).isWhitespace }
    let tail = isPartial ? [] : try Transcript.historyMessages(rest, file: file, firstLine: nextLine, parentToolUseId: parent, marksTurns: hasMarkers)

    offset += UInt64(complete.count)
    firstLine = nextLine
    marksTurns = hasMarkers
    boundary = Data((boundary + complete.suffix(256)).suffix(256))
    stamp = current
    return Batch(entries: entries, tail: tail, replacesFile: !appends)
  }
}
