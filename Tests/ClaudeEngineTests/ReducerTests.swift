import Foundation
import Testing
@testable import ClaudeEngine

func fixtureMessages(_ name: String) throws -> [Message] {
  let url = try #require(Bundle.module.url(forResource: name, withExtension: "jsonl", subdirectory: "Fixtures"))

  return try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map { line in
    let data = Data(line.utf8)
    return try Message.decode(try JSONDecoder().decode(JSONValue.self, from: data), from: data)
  }
}

struct TaskListTests {
  @Test func followsRecordedTaskCalls() throws {
    var list = TaskList()
    var snapshots: [[String]] = []

    for message in try fixtureMessages("tasks") where list.apply(message) {
      snapshots.append(list.tasks.map { "\($0.id):\($0.subject):\($0.status.rawValue)" })
    }

    #expect(snapshots == [
      ["1:Write greeting:pending"],
      ["1:Write greeting:pending", "2:Review greeting:pending"],
      ["1:Write greeting:in_progress", "2:Review greeting:pending"],
      ["1:Write greeting:completed", "2:Review greeting:pending"],
      ["1:Write greeting:completed"]
    ])
    #expect(list.tasks.first?.description == "Write the greeting")
  }

  @Test func taskListResultReplacesAndKeepsDetails() throws {
    var list = TaskList()
    let frames: [JSONValue] = [
      ["type": "assistant", "message": ["id": "m", "model": "x", "content": [["type": "tool_use", "id": "t1", "name": "TaskCreate", "input": ["subject": "A", "description": "Do A", "activeForm": "Doing A"]]]], "parent_tool_use_id": nil],
      ["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "t1", "content": "ok"]]], "tool_use_result": ["task": ["id": "1", "subject": "A"]]],
      ["type": "assistant", "message": ["id": "m", "model": "x", "content": [["type": "tool_use", "id": "t2", "name": "TaskList", "input": [:]]]], "parent_tool_use_id": nil],
      ["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "t2", "content": "ok"]]], "tool_use_result": ["tasks": [["id": "1", "subject": "A", "status": "in_progress", "blockedBy": []], ["id": "7", "subject": "B", "status": "pending", "owner": "agent", "blockedBy": ["1"]]]]]
    ]

    for frame in frames {
      let data = try frame.encoded()
      list.apply(try Message.decode(frame, from: data))
    }

    #expect(list.tasks.map(\.id) == ["1", "7"])
    #expect(list.tasks[0].activeForm == "Doing A")
    #expect(list.tasks[0].description == "Do A")
    #expect(list.tasks[0].status == .inProgress)
    #expect(list.tasks[1].blockedBy == ["1"])
    #expect(list.tasks[1].owner == "agent")
  }

  @Test func rebuildsFromATranscript() throws {
    var transcript = Transcript()
    for message in try fixtureMessages("tasks") { transcript.apply(message) }

    #expect(TaskList(transcript).tasks.map { "\($0.id):\($0.subject):\($0.status.rawValue)" } == ["1:Write greeting:completed"])
    #expect(TaskList(Transcript()).tasks.isEmpty)
  }

  @Test func rebuildFollowsTimeAcrossThreads() throws {
    func call(_ id: String, _ name: String, _ input: JSONValue, at time: String, parent: JSONValue = nil) -> JSONValue {
      ["type": "assistant", "timestamp": .string("2026-11-20T10:00:\(time).000Z"), "message": ["id": "m", "model": "x", "content": [["type": "tool_use", "id": .string(id), "name": .string(name), "input": input]]], "parent_tool_use_id": parent]
    }

    func result(_ id: String, _ output: JSONValue, at time: String, parent: JSONValue = nil) -> JSONValue {
      ["type": "user", "timestamp": .string("2026-11-20T10:00:\(time).000Z"), "message": ["content": [["type": "tool_result", "tool_use_id": .string(id), "content": "ok"]]], "parent_tool_use_id": parent, "tool_use_result": output]
    }

    // The subagent marks the task in progress before the main thread completes it, but its frames sit in another thread.
    let frames = [
      call("k1", "TaskCreate", ["subject": "A"], at: "01"), result("k1", ["task": ["id": "1", "subject": "A"]], at: "02"),
      call("agent-1", "Agent", ["description": "Work"], at: "03"),
      call("k2", "TaskUpdate", ["taskId": "1", "status": "in_progress"], at: "04", parent: "agent-1"), result("k2", ["success": true], at: "05", parent: "agent-1"),
      call("k3", "TaskUpdate", ["taskId": "1", "status": "completed"], at: "06"), result("k3", ["success": true], at: "07")
    ]
    var transcript = Transcript()
    var live = TaskList()

    for frame in frames {
      let message = try Message.decode(frame, from: try frame.encoded())
      transcript.apply(message)
      live.apply(message)
    }

    #expect(live.tasks.map(\.status) == [.completed])
    #expect(TaskList(transcript).tasks == live.tasks)
  }

  @Test func taskToolsOptionSetsEnvironment() {
    var options = SessionOptions(workingDirectory: URL(filePath: "/tmp"))
    #expect(options.environment(searchPath: "/bin")["CLAUDE_CODE_ENABLE_TODO_TOOLS"] == nil)
    options.enableTaskTools = true
    #expect(options.environment(searchPath: "/bin")["CLAUDE_CODE_ENABLE_TODO_TOOLS"] == "1")
  }
}

extension SessionTests {
  @Test func planApprovalSwitchesMode() async throws {
    let proposal = Recorder<PlanProposal>()
    let session = try makeSession { request in
      guard let plan = request.plan else { return .deny(message: "not a plan") }
      await proposal.set(plan)
      return .approvePlan(continuingIn: .acceptEdits)
    }
    var events = session.events.makeAsyncIterator()
    try await session.start()
    try await session.send("plan")
    let reply = try #require(await waitFor(&events, toolResultReply))

    #expect(await proposal.value == PlanProposal(text: "Step one", filePath: "/tmp/plan.md"))
    #expect(reply["response"]?["behavior"] == "allow")
    #expect(reply["response"]?["updatedPermissions"] == [["type": "setMode", "mode": "acceptEdits", "destination": "session"]])
    await session.close()
  }

  @Test func planRejectionSendsFeedback() async throws {
    let session = try makeSession { _ in .rejectPlan(feedback: "Add tests first") }
    var events = session.events.makeAsyncIterator()
    try await session.start()
    try await session.send("plan")
    let reply = try #require(await waitFor(&events, toolResultReply))

    #expect(reply["response"]?["behavior"] == "deny")
    #expect(reply["response"]?["message"] == "Add tests first")
    await session.close()
  }
}

struct TranscriptTests {
  @Test func groupsBackgroundSubagent() throws {
    var transcript = Transcript()
    for message in try fixtureMessages("subagent") { transcript.apply(message) }
    let agent = try #require(transcript.tasks.first)

    #expect(transcript.tasks.count == 1)
    #expect(agent.id == "toolu_01SzBwcFJFanzhddtSMrusWd")
    #expect(agent.kind == .agent)
    #expect(agent.subagentType == "general-purpose")
    #expect(agent.description == "Reading a.txt")
    #expect(agent.isBackground)
    #expect(agent.taskId == "a988c1189f641e0f8")
    #expect(agent.status == .completed)
    #expect(agent.lastToolName == "Read")
    #expect(agent.usage?.toolUses == 1)
    #expect(agent.summary?.contains("alpha") == true)
    #expect(agent.messages.count == 4)
    #expect(agent.messages.allSatisfy { $0.raw["parent_tool_use_id"]?.string == agent.id })
    #expect(transcript.messages.allSatisfy { $0.raw["parent_tool_use_id"]?.string == nil })
    #expect(transcript.messages.filter { if case .result = $0.kind { true } else { false } }.count == 2)
  }

  @Test func synchronousAgentCompletesFromToolResult() throws {
    var transcript = Transcript()
    let frames: [JSONValue] = [
      ["type": "assistant", "message": ["id": "m", "model": "x", "content": [["type": "tool_use", "id": "agent-1", "name": "Agent", "input": ["description": "Look", "prompt": "Find it", "subagent_type": "Explore"]]]], "parent_tool_use_id": nil],
      ["type": "assistant", "message": ["id": "m2", "model": "x", "content": [["type": "text", "text": "searching"]]], "parent_tool_use_id": "agent-1"],
      ["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "agent-1", "content": [["type": "text", "text": "[Subagent hand-back] The text below is the final report of a subagent this session delegated to. The report follows:\n  Found it\nagentId: abc"]]]]], "parent_tool_use_id": nil,
       "tool_use_result": ["status": "completed", "agentId": "abc", "content": [["type": "text", "text": "<tools-used-before-summary>Grep</tools-used-before-summary>\n"], ["type": "text", "text": "Found it"]]]]
    ]

    for frame in frames { transcript.apply(try Message.decode(frame, from: try frame.encoded())) }
    let agent = try #require(transcript.task("agent-1"))

    #expect(agent.status == .completed)
    #expect(agent.summary == "Found it")
    #expect(agent.taskId == "abc")
    #expect(!agent.isBackground)
    #expect(agent.messages.count == 1)
    #expect(transcript.messages.count == 2)
  }

  @Test func stoppedAgentRunsAgainWhenResumed() throws {
    var transcript = Transcript()
    let launch: [JSONValue] = [
      ["type": "assistant", "message": ["id": "m", "model": "x", "content": [["type": "tool_use", "id": "agent-1", "name": "Agent", "input": ["description": "Fix", "prompt": "Fix it"]]]], "parent_tool_use_id": nil],
      ["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "agent-1", "content": [["type": "text", "text": "launched"]]]]], "parent_tool_use_id": nil, "tool_use_result": ["status": "async_launched", "agentId": "abc"]]
    ]
    let resume: [JSONValue] = [
      ["type": "assistant", "message": ["id": "m2", "model": "x", "content": [["type": "tool_use", "id": "send-1", "name": "SendMessage", "input": ["to": "abc", "message": "Resume"]]]], "parent_tool_use_id": nil],
      ["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "send-1", "content": [["type": "text", "text": "Resuming agent abc"]]]]], "parent_tool_use_id": nil, "tool_use_result": ["success": true, "resumedAgentId": "abc"]]
    ]

    for frame in launch { transcript.apply(try Message.decode(frame, from: try frame.encoded())) }
    transcript.stopActiveTasks()
    for frame in resume { transcript.apply(try Message.decode(frame, from: try frame.encoded())) }
    let agent = try #require(transcript.task("agent-1"))

    #expect(agent.status == .running)
    #expect(agent.endedAt == nil)
  }
}

extension TranscriptTests {
  @Test func activeTasksFollowRecordedAgent() throws {
    var transcript = Transcript()
    var activeCounts: [Int] = []

    for message in try fixtureMessages("subagent") {
      transcript.apply(message)
      activeCounts.append(transcript.tasks.filter(\.status.isActive).count)
    }

    // background_tasks_changed names the agent one frame before task_started links it to its Agent call.
    #expect(activeCounts.max() == 2)
    #expect(activeCounts.last == 0)
  }

  @Test func backgroundBashLinksToItsCall() throws {
    var transcript = Transcript()
    let frames: [JSONValue] = [
      ["type": "assistant", "message": ["id": "m", "model": "x", "content": [["type": "tool_use", "id": "t1", "name": "Bash", "input": ["command": "sleep 5", "run_in_background": true]]]], "parent_tool_use_id": nil],
      ["type": "system", "subtype": "background_tasks_changed", "tasks": [["task_id": "b1", "task_type": "local_bash", "description": "sleep 5"]]],
      ["type": "system", "subtype": "task_started", "task_id": "b1", "tool_use_id": "t1", "task_type": "local_bash", "description": "sleep 5", "is_backgrounded": true],
      ["type": "system", "subtype": "task_notification", "task_id": "b1", "tool_use_id": "t1", "status": "killed", "output_file": "/tmp/b1.out"]
    ]

    for frame in frames { transcript.apply(try Message.decode(frame, from: try frame.encoded())) }
    let task = try #require(transcript.task("b1"))

    #expect(transcript.tasks.count == 1)
    #expect(task.kind == .bash)
    #expect(task.toolUseId == "t1")
    #expect(task.status == .killed)
    #expect(!task.status.isActive)
    #expect(task.outputFile == "/tmp/b1.out")
  }
}

struct TurnTests {
  @Test func groupsRecordedTurnAndPairsToolCall() throws {
    var transcript = Transcript()
    for message in try fixtureMessages("turn") { transcript.apply(message) }
    let turn = try #require(transcript.turns.first)
    let call = try #require(transcript.toolCall("toolu_01358G6u6kYjncpfC8f8GXKE"))

    #expect(transcript.turns.count == 1)
    #expect(turn.status == .completed)
    #expect(turn.messageRange == 0..<10)
    #expect(transcript.messages.count == 11)
    #expect(turn.toolCallIds == [call.id])
    #expect(call.name == "Bash")
    #expect(call.status == .completed)
    #expect(call.result?.isEmpty == false)
  }

  @Test func backgroundAgentWakeStartsSecondTurn() throws {
    var transcript = Transcript()
    for message in try fixtureMessages("subagent") { transcript.apply(message) }
    let agentId = "toolu_01SzBwcFJFanzhddtSMrusWd"
    let inner = try #require(transcript.toolCall("toolu_012vfj8C4LLdC3E3zQq1dyyx"))

    #expect(transcript.turns.count == 2)
    #expect(transcript.turns[0].messageRange == 0..<16)
    #expect(transcript.turns[0].toolCallIds == [agentId])
    #expect(transcript.turns[1].messageRange.lowerBound == 19)
    #expect(transcript.turns[1].prompt == nil)
    #expect(transcript.turns.allSatisfy { $0.status == .completed })
    #expect(transcript.toolCalls.count == 2)
    #expect(inner.parentToolUseId == agentId)
    #expect(inner.status == .completed)
  }

  @Test func replayedPromptsOpenTurnsAndErrorsFail() throws {
    var transcript = Transcript()
    let frames: [JSONValue] = [
      ["type": "user", "isReplay": true, "message": ["role": "user", "content": "Run it"], "parent_tool_use_id": nil],
      ["type": "assistant", "message": ["id": "m", "model": "x", "content": [["type": "tool_use", "id": "t1", "name": "Bash", "input": ["command": "false"]]]], "parent_tool_use_id": nil],
      ["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "t1", "content": "exit 1", "is_error": true]]], "parent_tool_use_id": nil, "tool_use_result": ["stderr": "exit 1"]],
      ["type": "result", "subtype": "error_during_execution", "is_error": true, "num_turns": 1, "duration_ms": 5, "duration_api_ms": 4],
      ["type": "user", "isReplay": true, "message": ["role": "user", "content": "Again"], "parent_tool_use_id": nil]
    ]

    for frame in frames { transcript.apply(try Message.decode(frame, from: try frame.encoded())) }
    let call = try #require(transcript.toolCall("t1"))

    #expect(transcript.turns.map(\.status) == [.failed, .running])
    #expect(transcript.turns.map { $0.prompt?.text } == ["Run it", "Again"])
    #expect(transcript.turns.map(\.messageRange) == [0..<4, 4..<5])
    #expect(call.status == .failed)
    #expect(call.output?["stderr"]?.string == "exit 1")
  }

  @Test func anInterruptedTurnEndsRatherThanFails() throws {
    var transcript = Transcript()
    let prompt: JSONValue = ["type": "user", "isReplay": true, "message": ["role": "user", "content": "Run it"], "parent_tool_use_id": nil]
    let result: JSONValue = ["type": "result", "subtype": "error_during_execution", "is_error": true, "num_turns": 1, "duration_ms": 5, "duration_api_ms": 4]

    transcript.apply(try Message.decode(prompt, from: try prompt.encoded()))
    transcript.interruptTurn()
    transcript.apply(try Message.decode(result, from: try result.encoded()))

    #expect(transcript.turns.map(\.status) == [.ended])
  }
}

struct ExportTests {
  @Test func markdownHasPromptsRepliesAndTools() throws {
    var transcript = Transcript()
    let frames: [JSONValue] = [
      ["type": "user", "isReplay": true, "message": ["role": "user", "content": "List files"], "parent_tool_use_id": nil],
      ["type": "assistant", "message": ["id": "m", "model": "x", "content": [["type": "text", "text": "Listing."], ["type": "tool_use", "id": "t1", "name": "Bash", "input": ["command": "ls"]]]], "parent_tool_use_id": nil],
      ["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "t1", "content": "a.txt"]]], "parent_tool_use_id": nil],
      ["type": "assistant", "message": ["id": "m2", "model": "x", "content": [["type": "text", "text": "One file: a.txt"]]], "parent_tool_use_id": nil]
    ]

    for frame in frames { transcript.apply(try Message.decode(frame, from: try frame.encoded())) }

    #expect(transcript.markdown() == "## User\n\nList files\n\n## Claude\n\nListing.\n\n> Bash: ls\n\n## Claude\n\nOne file: a.txt\n")
  }
}
