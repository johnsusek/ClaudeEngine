import Foundation

/// What the session list needs from one subagent: its transcript's summary, under the id `agent-<id>`, its meta, and its parent.
struct AgentSummary: Sendable {
  let summary: TranscriptSummary
  let agent: SessionAgent
  let description: String?
  /// The session, or for a nested agent the agent, whose Agent call started it.
  let parentId: String
  /// When its transcript or meta last changed.
  let stamp: Date

  private struct Meta: Decodable {
    let agentType: String?
    let description: String?
    let toolUseId: String?
    let spawnDepth: Int?
    let finished: Bool?
  }

  /// The subagents in `<folder>/<sessionId>/subagents` that have a meta naming their Agent call, leaving out the ones whose files are
  /// unchanged since the dates in `unchanged`. A nested agent's parent is the agent whose transcript holds its Agent call.
  static func read(of sessionId: String, in folder: URL, unchanged: [String: Date]) -> [AgentSummary] {
    let directory = folder.appending(path: "\(sessionId)/subagents")
    let keys: Set<URLResourceKey> = [.contentModificationDateKey]
    let files = ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))) ?? []).filter { $0.pathExtension == "jsonl" }

    return files.compactMap { file in
      let metaFile = file.deletingPathExtension().appendingPathExtension("meta.json")
      let dates = [file, metaFile].compactMap { try? $0.resourceValues(forKeys: keys).contentModificationDate }
      let id = file.deletingPathExtension().lastPathComponent
      guard let stamp = dates.max(), unchanged[id] != stamp else { return nil }

      guard let meta = try? JSONDecoder().decode(Meta.self, from: Data(contentsOf: metaFile)), let toolUseId = meta.toolUseId,
            let summary = try? TranscriptSummary.read(file, isAgent: true) else { return nil }

      let call = Data("\"\(toolUseId)\"".utf8)
      let caller = (meta.spawnDepth ?? 1) > 1 ? files.first { $0 != file && (try? Data(contentsOf: $0))?.range(of: call) != nil } : nil

      return AgentSummary(
        summary: summary,
        agent: SessionAgent(toolUseId: toolUseId, type: meta.agentType, isFinished: meta.finished == true),
        description: meta.description,
        parentId: caller?.deletingPathExtension().lastPathComponent ?? sessionId,
        stamp: stamp
      )
    }
  }
}
