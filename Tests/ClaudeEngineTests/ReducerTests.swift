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
    let agent = try #require(transcript.agents.first)

    #expect(transcript.agents.count == 1)
    #expect(agent.subagentType == "general-purpose")
    #expect(agent.description == "Read a.txt contents")
    #expect(agent.isBackground)
    #expect(agent.agentId == "a988c1189f641e0f8")
    #expect(agent.status == .completed)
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
      ["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "agent-1", "content": [["type": "text", "text": "Found it"]]]]], "parent_tool_use_id": nil, "tool_use_result": ["status": "completed", "agentId": "abc"]]
    ]

    for frame in frames { transcript.apply(try Message.decode(frame, from: try frame.encoded())) }
    let agent = try #require(transcript.agent("agent-1"))

    #expect(agent.status == .completed)
    #expect(agent.summary == "Found it")
    #expect(agent.agentId == "abc")
    #expect(!agent.isBackground)
    #expect(agent.messages.count == 1)
    #expect(transcript.messages.count == 2)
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
