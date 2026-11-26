import Foundation

/// What the session list needs from one `<session id>.jsonl`, read from its first message line and its last 64 KB.
struct TranscriptSummary: Sendable {
  let id: String
  let file: URL
  let workingDirectory: URL
  let gitBranch: String?
  let createdAt: Date?
  let updatedAt: Date
  let customTitle: String?
  let lastPrompt: String?

  private struct HeadLine: Decodable {
    let cwd: String?
    let gitBranch: String?
    let timestamp: String?
  }

  private struct TailLine: Decodable {
    let type: String?
    let customTitle: String?
    let lastPrompt: String?
  }

  private static let chunkSize = 65_536

  /// Nil for a transcript with no message yet, which has no working directory to file it under.
  static func read(_ url: URL) throws -> TranscriptSummary? {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }

    guard let head = try firstLine(in: handle, where: { $0.cwd != nil }), let cwd = head.cwd else { return nil }
    let size = try handle.seekToEnd()
    try handle.seek(toOffset: size > UInt64(chunkSize) ? size - UInt64(chunkSize) : 0)
    let tail = (try handle.readToEnd() ?? Data()).split(separator: UInt8(ascii: "\n")).reversed().compactMap { try? JSONDecoder().decode(TailLine.self, from: Data($0)) }

    return TranscriptSummary(
      id: url.deletingPathExtension().lastPathComponent,
      file: url,
      workingDirectory: URL(filePath: cwd, directoryHint: .isDirectory),
      gitBranch: head.gitBranch,
      createdAt: head.timestamp.flatMap { try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse($0) },
      updatedAt: try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .distantPast,
      // A long transcript can push its title line out of the tail; the CLI also keeps the title beside the transcript.
      customTitle: tail.first { $0.type == "custom-title" }?.customTitle ?? sidecarTitle(of: url),
      lastPrompt: tail.first { $0.type == "last-prompt" }?.lastPrompt
    )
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
