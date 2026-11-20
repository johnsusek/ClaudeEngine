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
    #expect(options.environment(searchPath: "/bin") == ["PATH": "/bin", "CLAUDE_CODE_ENABLE_TODO_TOOLS": "1"])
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
