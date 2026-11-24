import Foundation
import Testing
@testable import ClaudeEngine

/// What a transcript view reads from a turn beyond its messages: dates, line counts and items.
struct TurnDetailTests {
  func transcript(_ frames: [JSONValue]) throws -> Transcript {
    var transcript = Transcript()
    for frame in frames { transcript.apply(try Message.decode(frame, from: try frame.encoded())) }
    return transcript
  }

  func date(_ text: String) throws -> Date {
    try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)
  }

  @Test func framesCarryDates() throws {
    let dated: JSONValue = ["type": "user", "timestamp": "2026-11-20T17:42:40.375Z", "message": ["content": "hi"]]
    let whole: JSONValue = ["type": "user", "timestamp": "2026-11-20T17:42:40Z", "message": ["content": "hi"]]
    let undated: JSONValue = ["type": "system", "subtype": "status"]

    #expect(try Message.decode(dated, from: dated.encoded()).timestamp == date("2026-11-20T17:42:40.375Z"))
    #expect(try Message.decode(whole, from: whole.encoded()).timestamp == date("2026-11-20T17:42:40.000Z"))
    #expect(try Message.decode(undated, from: undated.encoded()).timestamp == nil)
  }

  @Test func recordedTurnHasStartAndResultDuration() throws {
    var transcript = Transcript()
    for message in try fixtureMessages("turn") { transcript.apply(message) }
    let turn = try #require(transcript.turns.first)
    let call = try #require(transcript.toolCalls.first)

    #expect(turn.startedAt == (try date("2026-11-20T17:42:40.295Z")))
    #expect(turn.duration == .milliseconds(3755))
    #expect(call.startedAt == (try date("2026-11-20T17:42:40.295Z")))
    #expect(call.endedAt == (try date("2026-11-20T17:42:40.375Z")))
    #expect(call.duration == .milliseconds(80))
  }

  @Test func turnWithoutResultSpansItsFrames() throws {
    var transcript = try transcript([
      ["type": "user", "isReplay": true, "timestamp": "2026-11-20T10:00:00.000Z", "message": ["content": "Go"], "parent_tool_use_id": nil],
      ["type": "assistant", "timestamp": "2026-11-20T10:00:02.000Z", "message": ["id": "m", "model": "x", "content": [["type": "tool_use", "id": "t1", "name": "Bash", "input": ["command": "sleep 60"]]]], "parent_tool_use_id": nil],
      ["type": "system", "subtype": "status"],
      ["type": "user", "timestamp": "2026-11-20T10:01:52.500Z", "message": ["content": [["type": "tool_result", "tool_use_id": "t1", "content": "ok"]]], "parent_tool_use_id": nil]
    ])
    let running = try #require(transcript.turns.first)

    #expect(running.startedAt == (try date("2026-11-20T10:00:00.000Z")))
    #expect(running.duration == nil)
    #expect(transcript.toolCall("t1")?.duration == .milliseconds(110_500))

    transcript.endTurn()
    #expect(transcript.turns.first?.duration == .milliseconds(112_500))
  }

  @Test func editAndWriteCountLines() throws {
    func call(_ id: String, _ name: String) -> JSONValue {
      ["type": "assistant", "message": ["id": "m", "model": "x", "content": [["type": "tool_use", "id": .string(id), "name": .string(name), "input": ["file_path": "/tmp/a.txt"]]]], "parent_tool_use_id": nil]
    }

    func result(_ id: String, _ output: JSONValue, isError: Bool = false) -> JSONValue {
      ["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": .string(id), "content": "done", "is_error": .bool(isError)]]], "parent_tool_use_id": nil, "tool_use_result": output]
    }

    let patch: JSONValue = [
      ["oldStart": 1, "oldLines": 3, "newStart": 1, "newLines": 4, "lines": [" one", "-two", "+2", "+2.5", " three"]],
      ["oldStart": 9, "oldLines": 2, "newStart": 10, "newLines": 1, "lines": ["-nine", " ten", "\\ No newline at end of file"]]
    ]
    let transcript = try transcript([
      call("edit", "Edit"), result("edit", ["filePath": "/tmp/a.txt", "oldString": "two", "newString": "2", "structuredPatch": patch]),
      call("create", "Write"), result("create", ["type": "create", "filePath": "/tmp/a.txt", "content": "one\ntwo\nthree\n", "structuredPatch": []]),
      call("ragged", "Write"), result("ragged", ["type": "create", "filePath": "/tmp/a.txt", "content": "one\r\ntwo", "structuredPatch": []]),
      call("crlf", "Write"), result("crlf", ["type": "create", "filePath": "/tmp/a.txt", "content": "one\r\ntwo\r\n", "structuredPatch": []]),
      call("empty", "Write"), result("empty", ["type": "create", "filePath": "/tmp/a.txt", "content": "", "structuredPatch": []]),
      call("update", "Write"), result("update", ["type": "update", "filePath": "/tmp/a.txt", "content": "a\nb\n", "structuredPatch": [["lines": ["-a", "+b"]]]]),
      call("failed", "Edit"), result("failed", "String to replace not found", isError: true),
      call("read", "Read"), result("read", ["type": "text", "file": ["content": "one\ntwo"]])
    ])

    #expect(transcript.toolCall("edit")?.lineDelta == LineDelta(output: ["structuredPatch": [["lines": ["+a", "+b", "-c", "-d"]]]]))
    #expect(transcript.toolCall("edit")?.lineDelta?.added == 2)
    #expect(transcript.toolCall("edit")?.lineDelta?.removed == 2)
    #expect(transcript.toolCall("create")?.lineDelta?.added == 3)
    #expect(transcript.toolCall("create")?.lineDelta?.removed == 0)
    #expect(transcript.toolCall("ragged")?.lineDelta?.added == 2)
    #expect(transcript.toolCall("crlf")?.lineDelta?.added == 2)
    #expect(transcript.toolCall("empty")?.lineDelta?.added == 0)
    #expect(transcript.toolCall("update")?.lineDelta?.added == 1)
    #expect(transcript.toolCall("update")?.lineDelta?.removed == 1)
    #expect(transcript.toolCall("failed")?.lineDelta == nil)
    #expect(transcript.toolCall("read")?.lineDelta == nil)
    #expect(patchLines(transcript.toolCall("edit")?.output) == ["@@ -1,3 +1,4 @@", " one", "-two", "+2", "+2.5", " three", "@@ -9,2 +10,1 @@", "-nine", " ten", "\\ No newline at end of file"])
    #expect(patchLines(transcript.toolCall("update")?.output) == ["-a", "+b"])
    #expect(patchLines(transcript.toolCall("crlf")?.output) == ["+one\r", "+two\r"])
    #expect(patchLines(transcript.toolCall("empty")?.output) == [])
    #expect(patchLines(transcript.toolCall("read")?.output) == nil)
  }

  @Test func changedFilesSumLinesPerFile() throws {
    func call(_ id: String, _ name: String, _ path: String, parent: JSONValue = nil) -> JSONValue {
      ["type": "assistant", "message": ["id": "m", "model": "x", "content": [["type": "tool_use", "id": .string(id), "name": .string(name), "input": ["file_path": .string(path)]]]], "parent_tool_use_id": parent]
    }

    func result(_ id: String, _ output: JSONValue, isError: Bool = false, parent: JSONValue = nil) -> JSONValue {
      ["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": .string(id), "content": "done", "is_error": .bool(isError)]]], "parent_tool_use_id": parent, "tool_use_result": output]
    }

    let transcript = try transcript([
      call("w1", "Write", "/tmp/new.txt"), result("w1", ["type": "create", "filePath": "/tmp/new.txt", "content": "one\ntwo\n", "structuredPatch": []]),
      call("e1", "Edit", "/tmp/old.txt"), result("e1", ["filePath": "/tmp/old.txt", "structuredPatch": [["lines": [" keep", "-a", "+b", "+c"]]]]),
      call("agent", "Agent", ""),
      call("e2", "Edit", "/tmp/new.txt", parent: "agent"), result("e2", ["filePath": "/tmp/new.txt", "structuredPatch": [["lines": ["-two", "+2"]]]], parent: "agent"),
      call("e3", "Edit", "/tmp/old.txt"), result("e3", "String to replace not found", isError: true),
      call("w2", "Write", "/tmp/old.txt"), result("w2", ["type": "update", "filePath": "/tmp/old.txt", "content": "x\n", "structuredPatch": [["lines": ["-b", "-c", "+x"]]]]),
      call("r1", "Read", "/tmp/other.txt"), result("r1", ["type": "text", "file": ["filePath": "/tmp/other.txt", "content": "one"]])
    ])

    #expect(transcript.changedFiles.map(\.path) == ["/tmp/new.txt", "/tmp/old.txt"])
    #expect(transcript.changedFiles.map(\.lineDelta) == [LineDelta(added: 3, removed: 1), LineDelta(added: 3, removed: 3)])
    #expect(transcript.changedFiles.map(\.isCreated) == [true, false])
  }

  @Test func recordedAgentHasStartAndEnd() throws {
    var transcript = Transcript()
    var running: ClaudeTask?

    for message in try fixtureMessages("subagent") {
      transcript.apply(message)
      if case .system("task_progress") = message.kind { running = transcript.tasks.first }
    }

    let agent = try #require(transcript.tasks.first)

    #expect(running?.startedAt == (try date("2026-11-20T17:59:24.024Z")))
    #expect(running?.endedAt == nil)
    #expect(running?.duration == nil)
    #expect(agent.startedAt == (try date("2026-11-20T17:59:24.024Z")))
    // `task_updated` carries `end_time` in epoch milliseconds.
    #expect(agent.endedAt == (try date("2026-11-20T17:59:28.667Z")))
    #expect(agent.duration == .milliseconds(4643))
  }

  @Test func tasksWithoutDatesOfTheirOwnUseTheNearestFrame() throws {
    let transcript = try transcript([
      ["type": "assistant", "timestamp": "2026-11-20T10:00:00.000Z", "message": ["id": "m", "model": "x", "content": [["type": "tool_use", "id": "agent-1", "name": "Agent", "input": ["description": "Look"]], ["type": "tool_use", "id": "t1", "name": "Bash", "input": ["command": "sleep 5", "run_in_background": true]]]], "parent_tool_use_id": nil],
      ["type": "assistant", "timestamp": "2026-11-20T10:00:03.000Z", "message": ["id": "m2", "model": "x", "content": [["type": "text", "text": "searching"]]], "parent_tool_use_id": "agent-1"],
      ["type": "system", "subtype": "task_started", "task_id": "b1", "tool_use_id": "t1", "task_type": "local_bash", "description": "sleep 5"],
      ["type": "system", "subtype": "task_started", "task_id": "m1", "task_type": "monitor", "description": "watch"],
      ["type": "user", "timestamp": "2026-11-20T10:00:09.500Z", "message": ["content": [["type": "tool_result", "tool_use_id": "agent-1", "content": "Found it"]]], "parent_tool_use_id": nil, "tool_use_result": ["status": "completed"]],
      ["type": "system", "subtype": "task_notification", "task_id": "b1", "tool_use_id": "t1", "status": "killed"]
    ])
    let agent = try #require(transcript.task("agent-1"))
    let bash = try #require(transcript.task("b1"))
    let monitor = try #require(transcript.task("m1"))

    #expect(agent.duration == .milliseconds(9500))
    // The Bash call's own frame dates its task; the monitor has no call, so the last dated frame does.
    #expect(bash.startedAt == (try date("2026-11-20T10:00:00.000Z")))
    #expect(bash.endedAt == (try date("2026-11-20T10:00:09.500Z")))
    #expect(monitor.startedAt == (try date("2026-11-20T10:00:03.000Z")))
    #expect(monitor.endedAt == nil)
  }

  @Test func stoppingActiveTasksLeavesFinishedOnesAlone() throws {
    var transcript = try transcript([
      ["type": "assistant", "timestamp": "2026-11-20T10:00:00.000Z", "message": ["id": "m", "model": "x", "content": [["type": "tool_use", "id": "done", "name": "Agent", "input": ["description": "First"]], ["type": "tool_use", "id": "cut", "name": "Agent", "input": ["description": "Second"]]]], "parent_tool_use_id": nil],
      ["type": "user", "timestamp": "2026-11-20T10:00:05.000Z", "message": ["content": [["type": "tool_result", "tool_use_id": "done", "content": "ok"]]], "parent_tool_use_id": nil, "tool_use_result": ["status": "completed"]],
      ["type": "assistant", "timestamp": "2026-11-20T10:00:08.000Z", "message": ["id": "m2", "model": "x", "content": [["type": "text", "text": "working"]]], "parent_tool_use_id": "cut"],
      ["type": "assistant", "timestamp": "2026-11-20T10:00:09.000Z", "message": ["id": "m3", "model": "x", "content": [["type": "text", "text": "meanwhile"]]], "parent_tool_use_id": nil]
    ])

    #expect(transcript.tasks.map(\.status) == [.completed, .running])
    transcript.stopActiveTasks()

    #expect(transcript.tasks.map(\.status) == [.completed, .stopped])
    #expect(transcript.task("done")?.duration == .seconds(5))
    // The agent's own last frame dates its end, not a later frame of the main thread.
    #expect(transcript.task("cut")?.duration == .seconds(8))
  }

  @Test func itemsListMainThreadBlocksInOrder() throws {
    let transcript = try transcript([
      ["type": "user", "isReplay": true, "uuid": "u1", "message": ["content": "Go"], "parent_tool_use_id": nil],
      ["type": "assistant", "uuid": "a1", "message": ["id": "m1", "model": "x", "content": [["type": "thinking", "thinking": "Hmm", "signature": "s"], ["type": "text", "text": "Looking."]]], "parent_tool_use_id": nil],
      ["type": "assistant", "uuid": "a2", "message": ["id": "m1", "model": "x", "content": [["type": "tool_use", "id": "agent-1", "name": "Agent", "input": ["description": "Scan"]]]], "parent_tool_use_id": nil],
      ["type": "assistant", "uuid": "x1", "message": ["id": "m2", "model": "x", "content": [["type": "text", "text": "inside the agent"], ["type": "tool_use", "id": "read-1", "name": "Read", "input": [:]]]], "parent_tool_use_id": "agent-1"],
      ["type": "user", "isReplay": true, "uuid": "u2", "turnOrigin": "task_notification", "message": ["content": "Also check b"], "parent_tool_use_id": nil],
      ["type": "user", "uuid": "u3", "message": ["content": [["type": "tool_result", "tool_use_id": "agent-1", "content": "ok"]]], "parent_tool_use_id": nil],
      ["type": "assistant", "message": ["id": "m3", "model": "x", "content": [["type": "redacted_thinking", "data": "zzz"], ["type": "text", "text": "Done."]]], "parent_tool_use_id": nil],
      ["type": "result", "subtype": "success", "is_error": false, "num_turns": 1, "duration_ms": 5, "duration_api_ms": 4],
      ["type": "assistant", "uuid": "a4", "message": ["id": "m4", "model": "x", "content": [["type": "text", "text": "A task finished."]]], "parent_tool_use_id": nil],
      ["type": "user", "isReplay": true, "uuid": "u4", "message": ["content": "Thanks"], "parent_tool_use_id": nil]
    ])

    #expect(transcript.turns.count == 2)
    #expect(transcript.turns[0].prompt?.text == "Go")
    #expect(transcript.turns[0].items.map(\.id) == ["a1#0", "a1#1", "agent-1", "u2#0", "message-5#0", "message-5#1"])
    #expect(transcript.turns[0].items.map(\.content) == [.thinking("Hmm"), .text("Looking."), .toolCall("agent-1"), .prompt([.text("Also check b")], origin: "task_notification"), .thinking(""), .text("Done.")])
    #expect(transcript.turns[0].toolCallIds == ["agent-1"])
    // A prompt that arrives after the turn has content stays in order instead of becoming the turn's prompt.
    #expect(transcript.turns[1].prompt == nil)
    #expect(transcript.turns[1].items.map(\.content) == [.text("A task finished."), .prompt([.text("Thanks")], origin: nil)])
  }

  @Test func loadedItemsHaveTheIdsTheyHadLive() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "claude-items-\(UUID().uuidString).jsonl")
    defer { try? FileManager.default.removeItem(at: file) }
    let replies: [JSONValue] = [
      ["type": "assistant", "uuid": "a1", "message": ["id": "m1", "model": "x", "role": "assistant", "content": [["type": "thinking", "thinking": "Hmm", "signature": "s"], ["type": "text", "text": "On it."]]], "parent_tool_use_id": nil],
      ["type": "assistant", "uuid": "a2", "message": ["id": "m1", "model": "x", "role": "assistant", "content": [["type": "tool_use", "id": "t1", "name": "Bash", "input": ["command": "ls"]]]], "parent_tool_use_id": nil]
    ]
    let live = try transcript([["type": "user", "isReplay": true, "uuid": "u1", "message": ["content": "Go"], "parent_tool_use_id": nil]] + replies)
    let saved: [JSONValue] = [["type": "user", "uuid": "u1", "turnPosition": ["turnIndex": 1], "message": ["role": "user", "content": "Go"]]] + replies
    try saved.map { String(decoding: try $0.encoded(), as: UTF8.self) }.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
    let loaded = try Transcript(contentsOf: file)

    #expect(live.turns.first?.items.map(\.id) == ["a1#0", "a1#1", "t1"])
    #expect(loaded.turns.first?.items == live.turns.first?.items)
  }

  @Test func endingATurnClosesItWithoutAResult() throws {
    var transcript = try transcript([
      ["type": "user", "isReplay": true, "timestamp": "2026-11-20T10:00:00.000Z", "message": ["content": "Go"], "parent_tool_use_id": nil],
      ["type": "assistant", "timestamp": "2026-11-20T10:00:02.000Z", "message": ["id": "m", "model": "x", "content": [["type": "tool_use", "id": "t1", "name": "Bash", "input": ["command": "sleep 600"]]]], "parent_tool_use_id": nil]
    ])

    let again: JSONValue = ["type": "user", "isReplay": true, "message": ["content": "Again"], "parent_tool_use_id": nil]
    transcript.endTurn()
    transcript.apply(try Message.decode(again, from: try again.encoded()))

    #expect(transcript.turns.map(\.status) == [.ended, .running])
    #expect(transcript.turns.map { $0.prompt?.text } == ["Go", "Again"])
    #expect(transcript.turns[0].items.map(\.content) == [.toolCall("t1")])
    #expect(transcript.toolCall("t1")?.status == .running)
  }
}
