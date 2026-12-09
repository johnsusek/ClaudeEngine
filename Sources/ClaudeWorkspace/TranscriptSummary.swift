import ClaudeEngine
import Foundation

/// What the session list needs from one `<session id>.jsonl`, or a subagent's `agent-<id>.jsonl`, read from its first message line and its last 64 KB.
struct TranscriptSummary: Sendable {
  let id: String
  let file: URL
  let workingDirectory: URL
  let gitBranch: String?
  let createdAt: Date?
  let updatedAt: Date
  let customTitle: String?
  let lastPrompt: String?
  /// The newest `wrap_up` recap in the tail, else the newest reply.
  let closing: String?

  private struct HeadLine: Decodable {
    let cwd: String?
    let gitBranch: String?
    let timestamp: String?
    let message: HeadMessage?
  }

  /// A prompt's text, nil for content blocks.
  private struct HeadMessage: Decodable {
    let content: String?

    private enum CodingKeys: String, CodingKey { case content }

    init(from decoder: any Decoder) throws { content = try? decoder.container(keyedBy: CodingKeys.self).decode(String.self, forKey: .content) }
  }

  private struct TailLine: Decodable {
    let type: String?
    let customTitle: String?
    let lastPrompt: String?
    let isSidechain: Bool?
    let turnPosition: JSONValue?
    let origin: JSONValue?
  }

  private static let chunkSize = 65_536

  /// Nil for a transcript with no message yet, which has no working directory to file it under. A subagent's transcript is all
  /// sidechain lines, and its first line is its prompt.
  static func read(_ url: URL, isAgent: Bool = false) throws -> TranscriptSummary? {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }

    guard let head = try firstLine(in: handle, where: { $0.cwd != nil }), let cwd = head.cwd else { return nil }
    let size = try handle.seekToEnd()
    try handle.seek(toOffset: size > UInt64(chunkSize) ? size - UInt64(chunkSize) : 0)
    let lines = (try handle.readToEnd() ?? Data()).split(separator: UInt8(ascii: "\n")).reversed().compactMap { line in (try? JSONDecoder().decode(TailLine.self, from: Data(line))).map { (data: Data(line), line: $0) } }
    let tail = lines.map(\.line)
    // The closing comes from the last turn only, so a turn stopped before any reply does not show the previous turn's answer.
    // A prompt opens a turn as `TranscriptHistory` reads it: a line with `turnPosition`, or with `origin` where no line has one.
    let marksTurns = tail.contains { $0.turnPosition != nil }
    let lastTurn = isAgent ? lines[...] : lines.prefix { $0.line.type != "user" || $0.line.isSidechain == true || (marksTurns ? $0.line.turnPosition : $0.line.origin) == nil }
    let replies = lastTurn.lazy.filter { $0.line.type == "assistant" && ($0.line.isSidechain ?? false) == isAgent }.compactMap { try? JSONDecoder().decode(AssistantMessage.self, from: $0.data).message.content }

    return TranscriptSummary(
      id: url.deletingPathExtension().lastPathComponent,
      file: url,
      workingDirectory: URL(filePath: cwd, directoryHint: .isDirectory),
      gitBranch: head.gitBranch,
      createdAt: head.timestamp.flatMap { try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse($0) },
      updatedAt: try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .distantPast,
      // A long transcript can push its title line out of the tail; the CLI also keeps the title beside the transcript.
      customTitle: tail.first { $0.type == "custom-title" }?.customTitle ?? sidecarTitle(of: url),
      // A process that quit before its first reply wrote no `last-prompt` line, and only the first prompt names the session.
      lastPrompt: isAgent ? head.message?.content : tail.first { $0.type == "last-prompt" }?.lastPrompt ?? head.message?.content,
      closing: closing(of: replies)
    )
  }

  /// The newest `wrap_up` recap, Theseus's or the desktop app's, else the newest reply text. `contents` runs newest first.
  static func closing(of contents: some Sequence<[ContentBlock]>) -> String? {
    var reply: String?

    for content in contents {
      for block in content.reversed() {
        if case .toolUse(_, let name, let input) = block, name.hasSuffix("__wrap_up"), let recap = input["recap"]?.string, !recap.isEmpty { return recap }

        if reply == nil, case .text(let text) = block, !text.allSatisfy(\.isWhitespace) { reply = text }
      }
    }

    return reply
  }

  /// The title in `<session id>/custom-title.json`, which newer CLIs write next to the transcript.
  private static func sidecarTitle(of url: URL) -> String? {
    let file = url.deletingPathExtension().appending(path: "custom-title.json")
    return (try? JSONDecoder().decode(TailLine.self, from: Data(contentsOf: file)))?.customTitle
  }

  /// Reads whole lines from the start until one decodes and passes `match`. Lines can be megabytes, so chunks accumulate.
  private static func firstLine(in handle: FileHandle, where match: (HeadLine) -> Bool) throws -> HeadLine? {
    var buffer = Data()

    while let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty {
      buffer.append(chunk)

      while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
        let line = buffer[buffer.startIndex..<newline]
        buffer.removeSubrange(buffer.startIndex...newline)
        if let head = try? JSONDecoder().decode(HeadLine.self, from: line), match(head) { return head }
      }
    }

    return (try? JSONDecoder().decode(HeadLine.self, from: buffer)).flatMap { match($0) ? $0 : nil }
  }
}
