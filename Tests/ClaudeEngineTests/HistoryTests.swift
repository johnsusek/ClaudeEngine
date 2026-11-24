import Foundation
import Testing
@testable import ClaudeEngine

struct HistoryTests {
  func write(_ lines: [JSONValue], to file: URL) throws {
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try lines.map { String(decoding: try $0.encoded(), as: UTF8.self) }.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
  }

  func assistant(_ id: String, _ block: JSONValue) -> JSONValue {
    ["type": "assistant", "uuid": .string(id), "message": ["id": .string(id), "model": "claude-test", "role": "assistant", "content": [block]]]
  }

  @Test func rebuildsTurnsToolCallsAndSubagents() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "claude-history-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let session = root.appending(path: "s1.jsonl")
    let agent = root.appending(path: "s1/subagents/agent-a1.jsonl")

    try write([
      ["type": "queue-operation", "operation": "enqueue"],
      ["type": "user", "uuid": "u1", "turnPosition": ["turnIndex": 1], "turnOrigin": "human", "message": ["role": "user", "content": "Look around"]],
      assistant("m1", ["type": "tool_use", "id": "agent-1", "name": "Agent", "input": ["description": "Scan", "prompt": "Scan it", "subagent_type": "Explore"]]),
      ["type": "user", "uuid": "u2", "toolUseResult": ["status": "completed", "agentId": "a1"], "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "agent-1", "content": "Found two files"]]]],
      ["type": "user", "uuid": "u3", "isMeta": true, "message": ["role": "user", "content": "<local-command-caveat>"]],
      assistant("m2", ["type": "text", "text": "Two files."]),
      ["type": "system", "subtype": "stop_hook_summary", "uuid": "s1"],
      ["type": "user", "uuid": "u4", "turnPosition": ["turnIndex": 2], "turnOrigin": "task_notification", "message": ["role": "user", "content": "<task-notification>done</task-notification>"]],
      assistant("m3", ["type": "text", "text": "Noted."]),
      ["type": "last-prompt", "lastPrompt": "Look around"]
    ], to: session)

    try write([
      ["type": "user", "uuid": "x1", "isSidechain": true, "message": ["role": "user", "content": "Scan it"]],
      assistant("x2", ["type": "tool_use", "id": "read-1", "name": "Read", "input": ["file_path": "/a"]]),
      ["type": "user", "uuid": "x3", "isSidechain": true, "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "read-1", "content": "a"]]]]
    ], to: agent)
    try #"{"toolUseId":"agent-1","spawnDepth":1,"finished":true}"#.write(to: root.appending(path: "s1/subagents/agent-a1.meta.json"), atomically: true, encoding: .utf8)

    let transcript = try Transcript(contentsOf: session)
    let task = try #require(transcript.task("agent-1"))
    let read = try #require(transcript.toolCall("read-1"))

    #expect(transcript.turns.map(\.status) == [.ended, .ended])
    #expect(transcript.turns.map { $0.prompt?.text } == ["Look around", "<task-notification>done</task-notification>"])
    #expect(transcript.turns.map(\.origin) == ["human", "task_notification"])
    #expect(transcript.turns[0].toolCallIds == ["agent-1"])
    #expect(transcript.messages.count == 6)
    #expect(transcript.toolCall("agent-1")?.output?["agentId"]?.string == "a1")
    #expect(task.status == .completed)
    #expect(task.taskId == "a1")
    #expect(task.messages.count == 3)
    #expect(read.parentToolUseId == "agent-1")
    #expect(read.status == .completed)
  }

  @Test func messageSentMidTurnIsAPromptItem() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "claude-history-\(UUID().uuidString).jsonl")
    defer { try? FileManager.default.removeItem(at: file) }

    try write([
      ["type": "user", "uuid": "u1", "turnPosition": ["turnIndex": 1], "turnOrigin": "human", "message": ["role": "user", "content": "Pick a color"]],
      assistant("m1", ["type": "text", "text": "Which one?"]),
      ["type": "attachment", "uuid": "q1", "attachment": ["type": "queued_command", "prompt": "Make it violet", "humanTurn": true, "commandMode": "prompt"]],
      ["type": "attachment", "uuid": "q2", "attachment": ["type": "queued_command", "prompt": "<task-notification>done</task-notification>", "commandMode": "task-notification"]],
      assistant("m2", ["type": "text", "text": "Violet it is."])
    ], to: file)

    let transcript = try Transcript(contentsOf: file)

    #expect(transcript.turns.count == 1)
    #expect(transcript.turns[0].items.map(\.content) == [.text("Which one?"), .prompt([.text("Make it violet")], origin: "human"), .text("Violet it is.")])
  }

  @Test func compactionSummaryIsNotAPrompt() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "claude-history-\(UUID().uuidString).jsonl")
    defer { try? FileManager.default.removeItem(at: file) }

    try write([
      ["type": "user", "uuid": "u1", "turnPosition": ["turnIndex": 1], "turnOrigin": "human", "message": ["role": "user", "content": "Build it"]],
      assistant("m1", ["type": "text", "text": "Working."]),
      ["type": "system", "subtype": "compact_boundary", "uuid": "c1"],
      ["type": "user", "uuid": "u2", "turnPosition": ["turnIndex": 2], "turnOrigin": "human", "isCompactSummary": true, "message": ["role": "user", "content": "This session is being continued from a previous conversation."]],
      assistant("m2", ["type": "text", "text": "Done."]),
      ["type": "user", "uuid": "u3", "turnPosition": ["turnIndex": 3], "turnOrigin": "human", "message": ["role": "user", "content": "Thanks"]]
    ], to: file)

    let transcript = try Transcript(contentsOf: file)

    #expect(transcript.turns.map { $0.prompt?.text } == ["Build it", "Thanks"])
    #expect(transcript.turns[0].items.map(\.content) == [.text("Working."), .text("Done.")])
  }

  /// CLI 2.1.219 to 2.1.246 marked a prompt with `origin` and wrote no `turnPosition`.
  @Test func splitsTurnsWithoutTurnPosition() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "claude-history-\(UUID().uuidString).jsonl")
    defer { try? FileManager.default.removeItem(at: file) }

    try write([
      ["type": "user", "uuid": "u1", "promptId": "p1", "origin": ["kind": "human"], "message": ["role": "user", "content": "Look around"]],
      assistant("m1", ["type": "text", "text": "Looked."]),
      ["type": "user", "uuid": "u2", "promptId": "p1", "message": ["role": "user", "content": [["type": "text", "text": "[Request interrupted by user]"]]]],
      ["type": "user", "uuid": "u3", "promptId": "p2", "origin": ["kind": "task-notification"], "message": ["role": "user", "content": "<task-notification>done</task-notification>"]],
      assistant("m2", ["type": "text", "text": "Noted."])
    ], to: file)

    let transcript = try Transcript(contentsOf: file)

    #expect(transcript.turns.map { $0.prompt?.text } == ["Look around", "<task-notification>done</task-notification>"])
    #expect(transcript.turns.map(\.origin) == ["human", "task_notification"])
    #expect(transcript.turns.map(\.items.count) == [1, 1])
  }

  @Test func undecodableLineNamesItsPosition() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "claude-history-\(UUID().uuidString).jsonl")
    defer { try? FileManager.default.removeItem(at: file) }
    try write([["type": "user", "message": ["role": "user", "content": "hi"]], ["type": "assistant", "message": "not an object"]], to: file)

    #expect(throws: EngineError.self) { try Transcript(contentsOf: file) }
    do { _ = try Transcript(contentsOf: file) } catch let EngineError.historyLine(_, line, _) { #expect(line == 2) }
  }
}
