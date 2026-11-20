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
  /// frames, so only agents appear in `tasks`. Lines from rewound branches stay in, in file order,
  /// because the `parentUuid` chain also branches at parallel tool calls.
  public init(contentsOf sessionFile: URL) throws {
    self.init()

    for (index, line) in try Self.historyLines(sessionFile).enumerated() {
      try applyHistoryLine(line.value, data: line.data, parentToolUseId: nil, at: sessionFile, line: index + 1)
    }

    endTurn()

    let folder = sessionFile.deletingPathExtension().appending(path: "subagents")
    guard FileManager.default.fileExists(atPath: folder.path) else { return }

    let agents = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "jsonl" }.map { file in
      let meta = file.deletingPathExtension().appendingPathExtension("meta.json")
      return (file, try? JSONDecoder().decode(SubagentMeta.self, from: Data(contentsOf: meta)))
    }

    // A nested agent's messages need its parent agent's Agent call applied first.
    for (file, meta) in agents.sorted(by: { ($0.1?.spawnDepth ?? 0) < ($1.1?.spawnDepth ?? 0) }) {
      guard let toolUseId = meta?.toolUseId else { continue }

      for (index, line) in try Self.historyLines(file).enumerated() {
        try applyHistoryLine(line.value, data: line.data, parentToolUseId: toolUseId, at: file, line: index + 1)
      }

      if meta?.finished == true, let index = tasks.firstIndex(where: { $0.id == toolUseId }), tasks[index].status.isActive {
        tasks[index].status = .completed
      }
    }
  }

  private static func historyLines(_ file: URL) throws -> [(value: JSONValue, data: Data)] {
    // Splitting bytes, not a String, skips grapheme breaking, which took half the load time on large files.
    try Data(contentsOf: file).split(separator: UInt8(ascii: "\n")).map { line in
      let data = Data(line)
      return (try JSONValue(parsing: data), data)
    }
  }

  /// Reshapes a transcript line into the stream-json frame the CLI would have sent, then applies it.
  private mutating func applyHistoryLine(_ line: JSONValue, data: Data, parentToolUseId: String?, at file: URL, line number: Int) throws {
    guard var fields = line.object, ["user", "assistant"].contains(line["type"]?.string), line["isMeta"]?.bool != true else { return }
    // Older CLIs kept subagent lines in the main file with nothing linking them to their Agent call.
    if parentToolUseId == nil, line["isSidechain"]?.bool == true { return }

    fields["parent_tool_use_id"] = parentToolUseId.map(JSONValue.string) ?? .null
    fields["tool_use_result"] = line["toolUseResult"]

    if parentToolUseId == nil, line["turnPosition"] != nil {
      endTurn()
      fields["isReplay"] = true
    }

    let frame = JSONValue.object(fields)

    do {
      // Typed models decode from the saved bytes, which already match them on the main thread.
      // A subagent's parent id exists only in the reshaped frame, so those lines decode from it.
      apply(try Message.decode(frame, from: parentToolUseId == nil ? data : try frame.encoded()))
    } catch {
      throw EngineError.historyLine(file: file.path, line: number, reason: String(describing: error))
    }
  }
}
