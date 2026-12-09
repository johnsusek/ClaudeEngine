import Foundation

extension Transcript {
  /// The agent the Agent call `toolUseId` started, as a conversation of its own: the call's prompt opens its one turn, the agent's
  /// messages run on its main thread, and the agents it started keep theirs. The turn ends once the agent stops being active.
  /// Nil when no such agent is in this transcript.
  public func agentTranscript(_ toolUseId: String) -> Transcript? {
    guard let task = task(toolUseId) else { return nil }

    var transcript = Transcript()
    let prompt = task.prompt ?? ""
    let date = task.startedAt.map { JSONValue.string($0.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))) } ?? .null
    let opening: JSONValue = ["type": "user", "message": ["role": "user", "content": .string(prompt)], "uuid": .string(toolUseId), "timestamp": date, "parent_tool_use_id": .null, "isReplay": true]

    if let message = try? Message.decode(opening, from: opening.encoded()) { transcript.apply(message) }

    for message in task.messages {
      // The agent's own copy of its prompt, which the opening already shows.
      if case .user(let user) = message.kind, user.content.text == prompt, !user.content.contains(where: { if case .toolResult = $0 { true } else { false } }) { continue }

      var fields = message.raw.object ?? [:]
      fields["parent_tool_use_id"] = .null
      transcript.apply(Message(kind: message.kind, raw: .object(fields)))
    }

    // Each nested agent's messages follow the call that started it, as the main transcript applies them.
    var queue = tasks.filter { $0.parentId == toolUseId }
    var seen: Set = [toolUseId]

    while !queue.isEmpty {
      let nested = queue.removeFirst()
      guard seen.insert(nested.id).inserted else { continue }

      for message in nested.messages { transcript.apply(message) }

      queue += tasks.filter { $0.parentId == nested.id }
    }

    // Task frames reach only the main transcript, which therefore knows each agent's state best.
    transcript.tasks = transcript.tasks.map { self.task($0.id) ?? $0 }

    if !task.status.isActive { transcript.endTurn() }

    return transcript
  }
}
