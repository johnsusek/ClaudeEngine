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

  @Test func followsAppendsPartialLinesOwnershipAndReplacement() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "claude-history-\(UUID().uuidString)")
    let file = directory.appending(path: "session.jsonl")
    defer { try? FileManager.default.removeItem(at: directory) }

    let prompt: JSONValue = ["type": "user", "uuid": "first", "turnPosition": ["turnIndex": 1], "message": ["role": "user", "content": "First"]]
    try write([prompt], to: file)
    var reader = TranscriptHistoryReader()
    #expect(try reader.read(file, leavesLastTurnOpen: true, keepsAgentsActive: true)?.turns.map(\.status) == [.running])
    #expect(try reader.read(file, leavesLastTurnOpen: true, keepsAgentsActive: true) == nil)

    let reply = try assistant("reply", ["type": "text", "text": "Finished"]).encoded()
    let handle = try FileHandle(forWritingTo: file)
    _ = try handle.seekToEnd()
    try handle.write(contentsOf: Data([10]) + reply.prefix(12))
    #expect(try reader.read(file, leavesLastTurnOpen: true, keepsAgentsActive: true)?.messages.compactMap(\.uuid) == ["first"])
    try handle.write(contentsOf: reply.dropFirst(12))
    #expect(try reader.read(file, leavesLastTurnOpen: true, keepsAgentsActive: true)?.messages.compactMap(\.uuid) == ["first", "reply"])
    try handle.write(contentsOf: Data([10]))
    try handle.close()
    #expect(try reader.read(file, leavesLastTurnOpen: false, keepsAgentsActive: false)?.turns.map(\.status) == [.ended])

    let replacement: JSONValue = ["type": "user", "uuid": "new", "turnPosition": ["turnIndex": 1], "message": ["role": "user", "content": "Replacement"]]
    try write([replacement], to: file)
    #expect(try reader.read(file, leavesLastTurnOpen: false, keepsAgentsActive: false)?.messages.compactMap(\.uuid) == ["new"])
  }

  @Test func followsSubagentAppendsWithoutAMainThreadWrite() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "claude-history-\(UUID().uuidString)")
    let file = directory.appending(path: "session.jsonl")
    let folder = directory.appending(path: "session/subagents")
    let agent = folder.appending(path: "agent.jsonl")
    defer { try? FileManager.default.removeItem(at: directory) }

    try write([assistant("call", ["type": "tool_use", "id": "worker", "name": "Agent", "input": ["description": "Read files"]])], to: file)
    try write([assistant("first", ["type": "text", "text": "Reading"])], to: agent)
    try Data(#"{"toolUseId":"worker","spawnDepth":1,"finished":false}"#.utf8).write(to: folder.appending(path: "agent.meta.json"))

    var reader = TranscriptHistoryReader()
    let initial = try reader.read(file, leavesLastTurnOpen: true, keepsAgentsActive: true)
    #expect(initial?.task("worker")?.messages.compactMap(\.uuid) == ["first"])

    let handle = try FileHandle(forWritingTo: agent)
    _ = try handle.seekToEnd()
    let reply = try assistant("second", ["type": "text", "text": "Read"]).encoded()
    try handle.write(contentsOf: Data([10]) + reply + Data([10]))
    try handle.close()

    let updated = try reader.read(file, leavesLastTurnOpen: true, keepsAgentsActive: true)
    #expect(updated?.task("worker")?.messages.compactMap(\.uuid) == ["first", "second"])
  }

  @Test func readsForkHistoryThroughItsMessage() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "claude-history-\(UUID().uuidString)")
    let file = directory.appending(path: "session.jsonl")
    let folder = directory.appending(path: "session/subagents")
    defer { try? FileManager.default.removeItem(at: directory) }

    func stamped(_ line: JSONValue, _ second: Int) -> JSONValue {
      guard case .object(var fields) = line else { return line }

      fields["timestamp"] = .string("2026-12-03T10:00:0\(second).000Z")
      return .object(fields)
    }

    try write([
      stamped(["type": "user", "uuid": "ask", "message": ["role": "user", "content": "Read"]], 0),
      stamped(assistant("call", ["type": "tool_use", "id": "worker", "name": "Agent", "input": ["description": "Read files"]]), 1),
      stamped(assistant("late", ["type": "tool_use", "id": "later", "name": "Agent", "input": ["description": "Later"]]), 4)
    ], to: file)
    try write([stamped(assistant("early", ["type": "text", "text": "Reading"]), 0), stamped(assistant("after", ["type": "text", "text": "Read"]), 3)], to: folder.appending(path: "worker.jsonl"))
    try Data(#"{"toolUseId":"worker","spawnDepth":1,"finished":false}"#.utf8).write(to: folder.appending(path: "worker.meta.json"))
    try write([stamped(assistant("orphan", ["type": "text", "text": "Later"]), 5)], to: folder.appending(path: "later.jsonl"))
    try Data(#"{"toolUseId":"later","spawnDepth":1,"finished":false}"#.utf8).write(to: folder.appending(path: "later.meta.json"))

    let fork = try TranscriptHistoryReader.read(file, through: "call")
    #expect(fork.messages.compactMap(\.uuid) == ["ask", "call"])
    #expect(fork.task("worker")?.messages.compactMap(\.uuid) == ["early"])
    #expect(fork.task("later") == nil)
    #expect(throws: EngineError.self) { try TranscriptHistoryReader.read(file, through: "missing") }
  }

  @Test func forkFileLeavesOutTheCallThatStartedIt() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "claude-history-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let session = root.appending(path: "s1.jsonl")
    let call: JSONValue = ["type": "tool_use", "id": "fork-1", "name": "Agent", "input": ["description": "Build", "prompt": "Build it", "subagent_type": "fork"]]

    try write([
      ["type": "user", "uuid": "u1", "turnPosition": ["turnIndex": 1], "turnOrigin": "human", "message": ["role": "user", "content": "Go"]],
      assistant("m1", call),
      ["type": "user", "uuid": "u2", "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "fork-1", "content": "Fork started"]]]]
    ], to: session)

    try write([
      ["type": "fork-context-ref", "agentId": "f1", "parentSessionId": "s1"],
      assistant("m1", call),
      ["type": "user", "uuid": "x1", "isSidechain": true, "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "fork-1", "content": "Fork started, and that fork is you."]]]],
      assistant("x2", ["type": "text", "text": "Built."])
    ], to: root.appending(path: "s1/subagents/agent-f1.jsonl"))
    try #"{"toolUseId":"fork-1","spawnDepth":1,"finished":true}"#.write(to: root.appending(path: "s1/subagents/agent-f1.meta.json"), atomically: true, encoding: .utf8)

    let transcript = try Transcript(contentsOf: session)

    #expect(transcript.tasks.map(\.id) == ["fork-1"])
    #expect(transcript.tasks[0].parentId == nil)
    #expect(transcript.tasks[0].messages.count == 1)
    #expect(transcript.toolCall("fork-1")?.parentToolUseId == nil)
    #expect(transcript.agentTranscript("fork-1")?.messages.count == 2)
  }

  @Test func agentTranscriptEndsWhenATaskIsItsOwnParent() {
    var transcript = Transcript()
    transcript.tasks = [ClaudeTask(id: "a", toolUseId: "a", parentId: "a", kind: .agent, description: "", prompt: "Loop")]

    #expect(transcript.agentTranscript("a")?.messages.count == 1)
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

  @Test func agentReadsAsAConversationOfItsOwn() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "claude-history-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let session = root.appending(path: "s1.jsonl")

    try write([
      ["type": "user", "uuid": "u1", "timestamp": "2026-12-03T10:00:00.000Z", "turnPosition": ["turnIndex": 1], "turnOrigin": "human", "message": ["role": "user", "content": "Look around"]],
      assistant("m1", ["type": "tool_use", "id": "agent-1", "name": "Agent", "input": ["description": "Scan", "prompt": "Scan it", "subagent_type": "Explore"]]),
      ["type": "user", "uuid": "u2", "toolUseResult": ["status": "completed", "agentId": "a1"], "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "agent-1", "content": "Found two files"]]]]
    ], to: session)
    try write([
      ["type": "user", "uuid": "x1", "isSidechain": true, "message": ["role": "user", "content": "Scan it"]],
      assistant("x2", ["type": "tool_use", "id": "read-1", "name": "Read", "input": ["file_path": "/a"]]),
      ["type": "user", "uuid": "x3", "isSidechain": true, "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "read-1", "content": "a"]]]],
      assistant("x4", ["type": "text", "text": "Two files."])
    ], to: root.appending(path: "s1/subagents/agent-a1.jsonl"))
    try #"{"toolUseId":"agent-1","spawnDepth":1,"finished":true}"#.write(to: root.appending(path: "s1/subagents/agent-a1.meta.json"), atomically: true, encoding: .utf8)

    let agent = try #require(try Transcript(contentsOf: session).agentTranscript("agent-1"))

    #expect(agent.turns.count == 1)
    #expect(agent.turns[0].prompt?.text == "Scan it")
    #expect(agent.turns[0].status == .ended)
    #expect(agent.turns[0].toolCallIds == ["read-1"])
    #expect(agent.turns[0].items.last?.content == .text("Two files."))
    #expect(agent.toolCall("read-1")?.status == .completed)
    #expect(try Transcript(contentsOf: session).agentTranscript("read-1") == nil)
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
    #expect(transcript.turns[0].items.map(\.content) == [.text("Which one?"), .prompt([.text("Make it violet")], origin: "human"), .prompt([.text("<task-notification>done</task-notification>")], origin: "task_notification"), .text("Violet it is.")])
  }

  /// A subagent that hands back while a turn runs leaves only a queued attachment, which becomes a prompt item carrying the report.
  @Test func handBackMidTurnIsAPromptItem() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "claude-history-\(UUID().uuidString).jsonl")
    defer { try? FileManager.default.removeItem(at: file) }
    let text = "<agent-message from=\"a75\">\n[Subagent hand-back] The report follows:\n  No file written.\n</agent-message>"
    let origin: JSONValue = ["kind": "peer", "from": "a75", "senderTaskId": "a75", "name": "general-purpose", "handback": true, "handbackReportText": "No file written."]

    try write([
      ["type": "user", "uuid": "u1", "turnPosition": ["turnIndex": 1], "turnOrigin": "human", "message": ["role": "user", "content": "Check it"]],
      assistant("m1", ["type": "text", "text": "Checking."]),
      ["type": "attachment", "uuid": "q1", "isMeta": true, "attachment": ["type": "queued_command", "prompt": .string(text), "commandMode": "prompt", "origin": origin]],
      assistant("m2", ["type": "text", "text": "It wrote nothing."])
    ], to: file)

    let transcript = try Transcript(contentsOf: file)

    #expect(transcript.turns.count == 1)
    #expect(transcript.turns[0].items.map(\.content)[1] == .prompt([.text(text)], origin: "peer", handback: Handback(origin: origin)))
    #expect(Handback(origin: origin)?.report == "No file written.")
  }

  /// The compaction's boundary stays in its turn as an item; the summary the CLI wrote for the model opens no turn.
  @Test func compactionSummaryIsNotAPrompt() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "claude-history-\(UUID().uuidString).jsonl")
    defer { try? FileManager.default.removeItem(at: file) }

    try write([
      ["type": "user", "uuid": "u1", "turnPosition": ["turnIndex": 1], "turnOrigin": "human", "message": ["role": "user", "content": "Build it"]],
      assistant("m1", ["type": "text", "text": "Working."]),
      ["type": "system", "subtype": "compact_boundary", "uuid": "c1", "compactMetadata": ["trigger": "auto", "preTokens": 182000]],
      ["type": "user", "uuid": "u2", "turnPosition": ["turnIndex": 2], "turnOrigin": "human", "isCompactSummary": true, "message": ["role": "user", "content": "This session is being continued from a previous conversation."]],
      assistant("m2", ["type": "text", "text": "Done."]),
      ["type": "user", "uuid": "u3", "turnPosition": ["turnIndex": 3], "turnOrigin": "human", "message": ["role": "user", "content": "Thanks"]]
    ], to: file)

    let transcript = try Transcript(contentsOf: file)

    #expect(transcript.turns.map { $0.prompt?.text } == ["Build it", "Thanks"])
    #expect(transcript.turns[0].items.map(\.content) == [.text("Working."), .compaction(trigger: "auto"), .text("Done.")])
  }

  /// Lines written for the user stay in their turn as notices, and the logged duration stands in for a turn without a result.
  @Test func keepsNoticesAndTurnDuration() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "claude-history-\(UUID().uuidString).jsonl")
    defer { try? FileManager.default.removeItem(at: file) }

    let retry: JSONValue = ["type": "system", "subtype": "api_error", "uuid": "e1", "level": "error", "error": ["message": "Connection error.", "formatted": "Connection lost while your computer was asleep"], "retryAttempt": 1, "maxRetries": 10]
    let pullRequest: JSONValue = ["type": "pr-link", "prNumber": 12, "prUrl": "https://github.com/owner/repo/pull/12", "prRepository": "owner/repo", "timestamp": "2026-11-22T18:00:44.803Z"]

    try write([
      ["type": "user", "uuid": "u1", "turnPosition": ["turnIndex": 1], "turnOrigin": "human", "timestamp": "2026-11-22T18:00:00.000Z", "message": ["role": "user", "content": "Open a PR"]],
      retry,
      assistant("m1", ["type": "text", "text": "Opened."]),
      pullRequest,
      ["type": "system", "subtype": "stop_hook_summary", "uuid": "s1"],
      ["type": "system", "subtype": "turn_duration", "uuid": "d1", "durationMs": 61000, "timestamp": "2026-11-22T18:01:05.000Z"],
      ["type": "system", "subtype": "hook_started", "uuid": "h1"]
    ], to: file)

    let transcript = try Transcript(contentsOf: file)

    #expect(transcript.turns.count == 1)
    #expect(transcript.turns[0].items.map(\.content) == [.notice("api_error", line: retry), .text("Opened."), .notice("pr-link", line: pullRequest)])
    #expect(transcript.turns[0].duration == .seconds(61))
  }

  /// A saved prompt records the permission mode it was sent in, and a notice the CLI writes after a turn ends stays with that turn.
  @Test func stampsTurnsWithTheirModeAndKeepsLateNotices() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "claude-history-\(UUID().uuidString).jsonl")
    defer { try? FileManager.default.removeItem(at: file) }

    let fallback: JSONValue = ["type": "system", "subtype": "model_fallback", "uuid": "f1", "content": "Switched to Sonnet because Opus is overloaded", "level": "warning"]

    try write([
      ["type": "user", "uuid": "u1", "turnPosition": ["turnIndex": 1], "permissionMode": "default", "message": ["role": "user", "content": "Plan it"]],
      assistant("m1", ["type": "text", "text": "Planned."]),
      ["type": "system", "subtype": "stop_hook_summary", "uuid": "s1"],
      fallback,
      ["type": "user", "uuid": "u2", "turnPosition": ["turnIndex": 2], "permissionMode": "auto", "message": ["role": "user", "content": "Build it"]],
      assistant("m2", ["type": "text", "text": "Built."]),
      ["type": "user", "uuid": "u3", "turnPosition": ["turnIndex": 3], "message": ["role": "user", "content": "Ship it"]]
    ], to: file)

    let transcript = try Transcript(contentsOf: file)

    #expect(transcript.turns.map(\.permissionMode) == [.default, .auto, .auto])
    #expect(transcript.turns[0].items.map(\.content) == [.text("Planned."), .notice("model_fallback", line: fallback)])
  }

  /// A live session reports its mode at launch and after every change, and the next turn starts in the last one reported.
  @Test func stampsLiveTurnsWithTheReportedMode() throws {
    func message(_ frame: JSONValue) throws -> Message { try Message.decode(frame, from: try frame.encoded()) }
    let initFrame: JSONValue = ["type": "system", "subtype": "init", "session_id": "s", "cwd": "/tmp", "model": "claude-test", "permissionMode": "default", "tools": [], "mcp_servers": [], "slash_commands": [], "output_style": "default", "apiKeySource": "none", "claude_code_version": "2.1.327"]
    let prompt: JSONValue = ["type": "user", "isReplay": true, "parent_tool_use_id": nil, "message": ["role": "user", "content": "Go"]]
    let result: JSONValue = ["type": "result", "subtype": "success", "is_error": false, "duration_ms": 10, "duration_api_ms": 10, "num_turns": 1, "session_id": "s"]
    var transcript = Transcript()

    for frame in [initFrame, prompt, result, ["type": "system", "subtype": "status", "status": nil, "permissionMode": "plan"], prompt] {
      transcript.apply(try message(frame))
    }

    #expect(transcript.turns.map(\.permissionMode) == [.default, .plan])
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

  /// An image pasted into a prompt the CLI took mid-turn is kept, also without text.
  @Test func midTurnImagePromptIsKept() throws {
    let image: JSONValue = ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": "iVBORw0KGgo="]]
    var transcript = Transcript()

    for frame: JSONValue in [
      ["type": "user", "uuid": "u1", "isReplay": true, "message": ["role": "user", "content": "Go"]],
      assistant("m1", ["type": "text", "text": "Going."]),
      ["type": "user", "uuid": "u2", "isReplay": true, "message": ["role": "user", "content": [image]]]
    ] { transcript.apply(try Message.decode(frame, from: try frame.encoded())) }

    #expect(transcript.turns.count == 1)
    #expect(transcript.turns[0].items.count == 2)
  }

  /// A subagent's hand-back is a meta line that opens a turn; the stop hooks' summary ends a turn a busy process still holds.
  @Test func handBackOpensATurnAndStopHooksEndOne() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "claude-history-\(UUID().uuidString).jsonl")
    defer { try? FileManager.default.removeItem(at: file) }

    try write([
      ["type": "user", "uuid": "u1", "turnPosition": ["turnIndex": 1], "turnOrigin": "human", "message": ["role": "user", "content": "Spawn"]],
      assistant("m1", ["type": "text", "text": "Spawned."]),
      ["type": "system", "subtype": "stop_hook_summary", "uuid": "s1"],
      ["type": "user", "uuid": "u2", "isMeta": true, "message": ["role": "user", "content": "<system-reminder>tools</system-reminder>"]],
      ["type": "user", "uuid": "u3", "isMeta": true, "turnPosition": ["turnIndex": 2], "turnOrigin": "peer", "origin": ["kind": "peer", "senderTaskId": "x1", "handback": true, "handbackReportText": "report"], "message": ["role": "user", "content": "<agent-message from=\"x1\">report</agent-message>"]],
      assistant("m2", ["type": "text", "text": "Got it."]),
      ["type": "system", "subtype": "stop_hook_summary", "uuid": "s2"]
    ], to: file)

    let transcript = try Transcript(contentsOf: file, leavesLastTurnOpen: true)

    #expect(transcript.turns.map { $0.prompt?.text } == ["Spawn", "<agent-message from=\"x1\">report</agent-message>"])
    #expect(transcript.turns.map(\.origin) == ["human", "peer"])
    #expect(transcript.turns.last?.handback?.agentId == "x1")
    #expect(transcript.turns.last?.handback?.report == "report")
    #expect(transcript.turns.last?.status != .running)
  }

  /// The CLI marks an agent finished when it stops, even while background work of its own runs on; its notice says it waits.
  @Test func agentWaitingOnItsOwnWorkStaysActive() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "claude-history-\(UUID().uuidString)")
    let file = folder.appending(path: "s.jsonl")
    let agents = folder.appending(path: "s/subagents")
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)

    func notice(_ summary: String, turn: Int) -> JSONValue {
      ["type": "user", "uuid": .string("n\(turn)"), "turnPosition": ["turnIndex": .number(Double(turn))], "turnOrigin": "task_notification", "message": ["role": "user", "content": .string("<task-notification>\n<task-id>x1</task-id>\n<status>completed</status>\n<summary>\(summary)</summary>\n</task-notification>")]]
    }

    let opening: [JSONValue] = [
      ["type": "user", "uuid": "u1", "turnPosition": ["turnIndex": 1], "turnOrigin": "human", "message": ["role": "user", "content": "Spawn"]],
      assistant("m1", ["type": "tool_use", "id": "a1", "name": "Agent", "input": ["description": "Wait"]]),
      ["type": "user", "uuid": "r1", "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "a1", "content": "launched"]]], "toolUseResult": ["status": "async_launched", "agentId": "x1"]],
      notice("Agent \"Wait\" is waiting on its own background work", turn: 2)
    ]
    try write([assistant("s1", ["type": "text", "text": "Waiting."])], to: agents.appending(path: "agent-x1.jsonl"))
    try Data(#"{"toolUseId":"a1","spawnDepth":1,"finished":true}"#.utf8).write(to: agents.appending(path: "agent-x1.meta.json"))

    try write(opening, to: file)
    #expect(try Transcript(contentsOf: file, keepsAgentsActive: true).task("a1")?.status.isActive == true)

    try write(opening + [notice("Agent \"Wait\" finished", turn: 3)], to: file)
    #expect(try Transcript(contentsOf: file, keepsAgentsActive: true).task("a1")?.status == .completed)

    let handback: JSONValue = ["type": "user", "uuid": "h1", "isMeta": true, "turnPosition": ["turnIndex": 3], "turnOrigin": "peer", "origin": ["kind": "peer", "senderTaskId": "x1", "handback": true, "handbackReportText": "Done."], "message": ["role": "user", "content": "<agent-message from=\"x1\">Done.</agent-message>"]]
    try write(opening + [handback], to: file)
    #expect(try Transcript(contentsOf: file, keepsAgentsActive: true).task("a1")?.status == .completed)
  }

  @Test func skipsCutOffLinesAndRepairsLoneSurrogates() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "claude-history-\(UUID().uuidString).jsonl")
    defer { try? FileManager.default.removeItem(at: file) }
    let lines = [
      #"{"type":"user","uuid":"u1","message":{"role":"user","content":"cut \ud83d"}}"#,
      #"{"type":"user","uuid":"u2","message":{"role":"user","content":"pair \ud83d\ude00, escaped \\ud83d"}}"#,
      #"{"type":"user","uuid":"u3","message":{"role":"user","con"#
    ]
    try Data(lines.joined(separator: "\n").utf8).write(to: file)

    let transcript = try Transcript(contentsOf: file)
    #expect(transcript.messages.count == 2)
    #expect(JSONValue.repairingLoneSurrogates(Data(lines[1].utf8)) == nil)
    #expect(JSONValue.repairingLoneSurrogates(Data(#""a\udc00\ud83d""#.utf8)) == Data(#""a\ufffd\ufffd""#.utf8))
  }

  @Test func undecodableLineNamesItsPosition() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "claude-history-\(UUID().uuidString).jsonl")
    defer { try? FileManager.default.removeItem(at: file) }
    try write([["type": "user", "message": ["role": "user", "content": "hi"]], ["type": "assistant", "message": "not an object"]], to: file)

    #expect(throws: EngineError.self) { try Transcript(contentsOf: file) }
    do { _ = try Transcript(contentsOf: file) } catch let EngineError.historyLine(_, line, _) { #expect(line == 2) }
  }

  @Test func halfWrittenLastLineWaitsForTheRest() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "claude-history-\(UUID().uuidString).jsonl")
    defer { try? FileManager.default.removeItem(at: file) }
    try Data(#"{"type":"user","message":{"role":"user","content":"hi"}}\#n{"type":"assistant","mess"#.utf8).write(to: file)

    #expect(try Transcript(contentsOf: file).messages.count == 1)
  }
}
