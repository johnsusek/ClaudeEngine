// snippet.hide
import ClaudeEngine
import Foundation

func confirm(_ title: String, detail: String) async -> Bool { true }
func ask(_ questions: [UserQuestion]) async -> [String: String] { [:] }

let options = SessionOptions(workingDirectory: URL(filePath: "/tmp"))

// snippet.show
let session = ClaudeSession(options: options) { request in
  if let plan = request.plan {
    return await confirm("Approve this plan?", detail: plan.text) ? .approvePlan(continuingIn: .acceptEdits) : .rejectPlan(feedback: "Keep it smaller.")
  }

  if !request.questions.isEmpty {
    return .answer(await ask(request.questions), to: request)
  }

  if let change = try? request.fileChange() {
    return await confirm("Edit \(change.path)?", detail: change.proposed) ? .allow() : .deny(message: "The user declined the edit.")
  }

  let detail = request.description ?? request.toolName
  return await confirm("Allow \(request.toolName)?", detail: detail) ? .allow() : .deny(message: "The user declined.")
}
