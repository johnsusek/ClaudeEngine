import Foundation
import Testing
@testable import ClaudeEngine

struct BackgroundTasksTests {
  @Test func followsRecordedAgentTask() throws {
    var tasks = BackgroundTasks()
    var runningCounts: [Int] = []

    for message in try fixtureMessages("subagent") where tasks.apply(message) {
      runningCounts.append(tasks.running.count)
    }

    let task = try #require(tasks.tasks.first)
    #expect(tasks.tasks.count == 1)
    #expect(task.id == "a988c1189f641e0f8")
    #expect(task.type == "local_agent")
    #expect(task.subagentType == "general-purpose")
    #expect(task.isBackground)
    #expect(task.lastToolName == "Read")
    #expect(task.status == "completed")
    #expect(task.usage?.toolUses == 1)
    #expect(task.summary?.contains("alpha") == true)
    #expect(runningCounts.first == 1)
    #expect(runningCounts.last == 0)
  }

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
    await #expect(throws: EngineError.commandFailed(command: "fake_cli.py --bg untrusted", stderr: "Workspace not trusted. Run `claude` once and accept the trust prompt, then retry.\n")) {
      _ = try await cli.startBackgroundSession("untrusted")
    }
  }
}
