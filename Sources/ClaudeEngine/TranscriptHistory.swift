import Foundation

extension Transcript {
  private struct SubagentMeta: Decodable {
    let toolUseId: String?
    let spawnDepth: Int?
    let finished: Bool?
  }

  /// Rebuilds a session's transcript from the CLI's `<session id>.jsonl` and the subagent
  /// transcripts in its `<session id>/subagents/` folder.
  ///
  /// The files hold no result frames, so every turn ends as `.ended`, and no `system/task_*`
  /// frames, so only agents appear in `tasks`. An agent the files do not mark finished reads as stopped. Lines from rewound branches stay in, in file order,
  /// because the `parentUuid` chain also branches at parallel tool calls.
  /// `leavesLastTurnOpen` is for a file another process is still writing mid-turn: its last turn stays running and its agents active.
  public init(contentsOf sessionFile: URL, leavesLastTurnOpen: Bool = false) throws {
    self.init()
    // Otherwise whatever the files leave active was cut off; no process is running it now.
    defer { if !leavesLastTurnOpen { stopActiveTasks() } }

    for entry in try Self.historyMessages(sessionFile, parentToolUseId: nil) {
      if entry.opensTurn { endTurn() }
      apply(entry.message)
    }

    if !leavesLastTurnOpen { endTurn() }

    let folder = sessionFile.deletingPathExtension().appending(path: "subagents")
    guard FileManager.default.fileExists(atPath: folder.path) else { return }

    let agents = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "jsonl" }.map { file in
      let meta = file.deletingPathExtension().appendingPathExtension("meta.json")
      return (file, try? JSONDecoder().decode(SubagentMeta.self, from: Data(contentsOf: meta)))
    }

    // A nested agent's messages need its parent agent's Agent call applied first.
    for (file, meta) in agents.sorted(by: { ($0.1?.spawnDepth ?? 0) < ($1.1?.spawnDepth ?? 0) }) {
      guard let toolUseId = meta?.toolUseId else { continue }

      for entry in try Self.historyMessages(file, parentToolUseId: toolUseId) { apply(entry.message) }

      if meta?.finished == true, let index = tasks.firstIndex(where: { $0.id == toolUseId }), tasks[index].status.isActive {
        tasks[index].status = .completed
        // A background agent's lines are the only dated record of when it finished.
        tasks[index].settleEnd(at: tasks[index].messages.last?.timestamp)
      }
    }
  }

  /// Parses and decodes a transcript's lines in parallel, which is pure per line, and returns the messages in file order.
  private static func historyMessages(_ file: URL, parentToolUseId: String?) throws -> [(message: Message, opensTurn: Bool)] {
    let data = try Data(contentsOf: file)
    let lines = lineRanges(data)
    // CLIs before 2.1.247 wrote no `turnPosition`; their prompts carry `origin` instead.
    let marksTurns = data.range(of: Data(#""turnPosition":"#.utf8)) != nil
    var results = [Result<(message: Message, opensTurn: Bool)?, any Error>](repeating: .success(nil), count: lines.count)

    results.withUnsafeMutableBufferPointer { buffer in
      nonisolated(unsafe) let buffer = buffer
      DispatchQueue.concurrentPerform(iterations: lines.count) { index in
        buffer[index] = Result { try historyMessage(data[lines[index].range], parentToolUseId: parentToolUseId, marksTurns: marksTurns) }
      }
    }

    return try zip(lines, results).compactMap { line, result in
      do {
        return try result.get()
      } catch {
        throw EngineError.historyLine(file: file.path, line: line.number, reason: String(describing: error))
      }
    }
  }

  /// Byte ranges and 1-based numbers of the non-empty lines. `memchr` finds newlines far faster than `Data.split`,
  /// which walks bytes through the generic Collection API and took a third of the load time.
  private static func lineRanges(_ data: Data) -> [(range: Range<Int>, number: Int)] {
    data.withUnsafeBytes { buffer in
      guard let base = buffer.baseAddress else { return [] }
      var lines: [(range: Range<Int>, number: Int)] = []
      var start = 0
      var number = 1

      while start < buffer.count {
        let end = memchr(base + start, Int32(UInt8(ascii: "\n")), buffer.count - start).map { UnsafeRawPointer($0) - base } ?? buffer.count
        if end > start { lines.append((start..<end, number)) }
        start = end + 1
        number += 1
      }

      return lines
    }
  }

  /// Reshapes a transcript line into the stream-json frame the CLI would have sent. Nil for lines that are not messages,
  /// and for compaction summaries, which the CLI wrote for the model, not the user.
  /// `opensTurn` marks a main-thread prompt, where the previous turn ends: a line with `turnPosition`, or with `origin` in a file that has no `turnPosition`.
  private static func historyMessage(_ data: Data, parentToolUseId: String?, marksTurns: Bool) throws -> (message: Message, opensTurn: Bool)? {
    let line = try JSONValue(parsing: data)

    // A message the user sent while a turn ran is kept only as an attachment line; it reads as the echo of a prompt taken mid-turn.
    if let queued = line["attachment"], line["type"]?.string == "attachment", queued["type"]?.string == "queued_command" {
      guard parentToolUseId == nil, queued["humanTurn"]?.bool == true, let prompt = queued["prompt"] else { return nil }

      let frame: JSONValue = ["type": "user", "message": ["role": "user", "content": prompt], "uuid": line["uuid"] ?? .null, "timestamp": line["timestamp"] ?? .null, "parent_tool_use_id": .null, "isReplay": true, "turnOrigin": "human"]
      return (try Message.decode(frame, from: try frame.encoded()), false)
    }

    guard var fields = line.object, ["user", "assistant"].contains(line["type"]?.string), line["isMeta"]?.bool != true, line["isCompactSummary"]?.bool != true else { return nil }
    // Older CLIs kept subagent lines in the main file with nothing linking them to their Agent call.
    if parentToolUseId == nil, line["isSidechain"]?.bool == true { return nil }

    let origin = line["origin"]?["kind"]?.string
    let opensTurn = parentToolUseId == nil && line["type"]?.string == "user" && (marksTurns ? line["turnPosition"] != nil : origin != nil)
    fields["parent_tool_use_id"] = parentToolUseId.map(JSONValue.string) ?? .null
    fields["tool_use_result"] = line["toolUseResult"]
    if opensTurn { fields["isReplay"] = true }
    // Older lines name the origin `task-notification` where `turnOrigin` says `task_notification`.
    if opensTurn, line["turnOrigin"] == nil, let origin { fields["turnOrigin"] = .string(origin.replacingOccurrences(of: "-", with: "_")) }

    let frame = JSONValue.object(fields)
    // Typed models decode from the saved bytes, which already match them on the main thread.
    // A subagent's parent id exists only in the reshaped frame, so those lines decode from it.
    return (try Message.decode(frame, from: parentToolUseId == nil ? data : try frame.encoded()), opensTurn)
  }
}
