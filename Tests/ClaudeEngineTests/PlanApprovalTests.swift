import Foundation
import Testing
@testable import ClaudeEngine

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
