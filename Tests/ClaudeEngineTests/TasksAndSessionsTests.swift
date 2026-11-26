import Foundation
import Testing
@testable import ClaudeEngine

struct WorkflowProposalTests {
  @Test func workflowProposalReadsMeta() throws {
    let script = """
      export const meta = {
        name: 'review-changes',
        description: "Review changed files",
        phases: [{ title: 'Review' }],
      }
      """
    let request = try PermissionRequest(requestId: "r", request: ["tool_name": "Workflow", "input": ["script": .string(script)]])

    #expect(request.workflow == WorkflowProposal(script: script, name: "review-changes", description: "Review changed files"))
    #expect(try PermissionRequest(requestId: "r", request: ["tool_name": "Bash", "input": [:]]).workflow == nil)
  }
}

struct UserQuestionTests {
  @Test func readsQuestionsAndSendsAnswersBack() throws {
    let questions: JSONValue = [
      ["question": "Which format?", "header": "Format", "multiSelect": false, "options": [["label": "Summary", "description": "Short"], ["label": "Full"]]],
      ["question": "Which sections?", "multiSelect": true, "options": [["label": "Intro"], ["label": "End"]]]
    ]
    let request = try PermissionRequest(requestId: "r", request: ["tool_name": "AskUserQuestion", "input": ["questions": questions], "tool_use_id": "toolu_1"])

    #expect(request.questions.map(\.question) == ["Which format?", "Which sections?"])
    #expect(request.questions[0].header == "Format")
    #expect(request.questions[0].options == [UserQuestion.Option(label: "Summary", description: "Short"), UserQuestion.Option(label: "Full", description: nil)])
    #expect(request.questions.map(\.multiSelect) == [false, true])
    #expect(try PermissionRequest(requestId: "r", request: ["tool_name": "Bash", "input": ["questions": questions]]).questions.isEmpty)

    let reply = try PermissionDecision.answer(["Which format?": "Summary", "Which sections?": "Intro, End"], to: request).json(for: request)

    #expect(reply["behavior"] == "allow")
    #expect(reply["toolUseID"] == "toolu_1")
    #expect(reply["updatedInput"]?["questions"] == questions)
    #expect(reply["updatedInput"]?["answers"] == ["Which format?": "Summary", "Which sections?": "Intro, End"])
  }
}

extension SessionTests {
  @Test func rulesHooksAndTaskControls() async throws {
    let session = try makeSession()
    try await session.start()
    let rules = try await session.permissionRules()
    let hooks = try await session.hooks()

    #expect(rules.rules.map(\.rule) == ["Bash(ls:*)"])
    #expect(rules.workspaceDirectories.first?.path == "/tmp")
    #expect(hooks.hooks.first?.displayText == "lint.sh")
    #expect(hooks.eventCatalog.first?.supportsMatcher == true)
    #expect(try await session.taskOutput("t1") == TaskOutput(output: "line 1\n", totalBytes: 7, truncated: false))
    try await session.stopTask("t1")
    try await session.updateSettings(["permissions": ["allow": ["Bash(ls:*)"]]], in: .localSettings)
    await session.close()
  }
}

extension ClaudeCLITests {
  @Test func backgroundSessions() async throws {
    let cli = try makeCLI()
    let sessions = try await cli.backgroundSessions(includeCompleted: true)

    #expect(sessions.map(\.id) == ["a333eb89", nil])
    #expect(sessions[0].state == "done")
    #expect(sessions[1].status == "busy")
    #expect(try await cli.startBackgroundSession("reply ok") == "a333eb89")
    await #expect(throws: EngineError.commandFailed(command: "fake_cli.py --bg -- untrusted", stderr: "Workspace not trusted. Run `claude` once and accept the trust prompt, then retry.\n")) {
      _ = try await cli.startBackgroundSession("untrusted")
    }
  }
}

extension SessionTests {
  func hostReply(_ event: SessionEvent) -> JSONValue? {
    guard case .message(let message) = event, case .system("host_reply") = message.kind else { return nil }
    return message.raw["reply"]
  }

  @Test func elicitationHandlerAnswersForm() async throws {
    let asked = Recorder<ElicitationRequest>()
    let session = try makeSession(elicitationHandler: { request in
      await asked.set(request)
      return .accept(content: ["project": "ENG"])
    })
    var events = session.events.makeAsyncIterator()
    try await session.start()
    try await session.send("elicit")
    let reply = await waitFor(&events, hostReply)
    let request = try #require(await asked.value)

    #expect(request.serverName == "tickets")
    #expect(request.mode == .form)
    #expect(request.propertyOrder == ["project"])
    #expect(request.requestedSchema?["properties"]?["project"]?["type"] == "string")
    #expect(reply?["response"] == ["action": "accept", "content": ["project": "ENG"]])
    await session.close()
  }

  @Test func elicitationWithoutHandlerDeclines() async throws {
    let session = try makeSession()
    var events = session.events.makeAsyncIterator()
    try await session.start()
    try await session.send("elicit")

    #expect(await waitFor(&events, hostReply)?["response"] == ["action": "decline"])
    await session.close()
  }

  @Test func userDialogsGetNoReply() async throws {
    let session = try makeSession()
    var events = session.events.makeAsyncIterator()
    try await session.start()
    try await session.send("dialog")
    var replies = 0
    var unhandled = 0

    _ = await waitFor(&events) { event -> String? in
      if hostReply(event) != nil { replies += 1 }
      if case .unhandledControlRequest = event { unhandled += 1 }
      return resultText(event)
    }

    #expect(replies == 0)
    #expect(unhandled == 1)
    await session.close()
  }
}

@Test func agentReportsDropTheHarnessWrapping() {
  let wrapped = "<tools-used-before-summary>Glob, Grep</tools-used-before-summary>\n  \n[Subagent hand-back] The text below is the final report of a subagent. The report follows:\n  There are 3 functions:\n  \n    1. `main`"

  #expect(agentReport(wrapped) == "There are 3 functions:\n\n  1. `main`")
  #expect(agentReport("<tools-used-before-summary>Read</tools-used-before-summary>\nDone.") == "Done.")
  #expect(agentReport("  Plain report, untouched.\n  Second line") == "Plain report, untouched.\n  Second line")
}

