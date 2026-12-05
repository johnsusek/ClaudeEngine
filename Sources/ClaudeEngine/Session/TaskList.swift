import Foundation

public struct TaskItem: Sendable, Hashable, Identifiable {
  public enum Status: String, Sendable {
    case pending
    case inProgress = "in_progress"
    case completed
  }

  public let id: String
  public var subject: String
  public var description: String
  /// Present-tense label for a task in progress, such as "Running tests".
  public var activeForm: String?
  public var status: Status
  public var owner: String?
  public var blocks: [String]
  public var blockedBy: [String]
}

/// The session's task list, rebuilt from TaskCreate, TaskUpdate, TaskList and TaskGet
/// calls in the message stream. Requires `SessionOptions.enableTaskTools`.
public struct TaskList: Sendable {
  public private(set) var tasks: [TaskItem] = []
  private var calls: [String: (name: String, input: JSONValue)] = [:]
  private static let toolNames: Set<String> = ["TaskCreate", "TaskUpdate", "TaskList", "TaskGet"]

  public init() {}

  /// The list a loaded transcript's task calls leave behind. The main thread's and the subagents' frames are replayed
  /// in the order of their dates, as a live session saw them; an undated frame keeps its place after the one before it.
  public init(_ transcript: Transcript) {
    var dated: [(date: Date, message: Message)] = []

    for thread in [transcript.messages] + transcript.tasks.map(\.messages) {
      var last = Date.distantPast

      for message in thread {
        last = message.timestamp ?? last
        dated.append((last, message))
      }
    }

    // The sort is stable, so frames with one date stay in thread order.
    for entry in dated.sorted(by: { $0.date < $1.date }) { apply(entry.message) }
  }

  /// Feeds one message. Returns true when `tasks` changed.
  @discardableResult
  public mutating func apply(_ message: Message) -> Bool {
    switch message.kind {
    case .assistant(let assistant):
      for case .toolUse(let id, let name, let input) in assistant.message.content where Self.toolNames.contains(name) {
        calls[id] = (name, input)
      }
      return false
    case .user(let user):
      guard let result = user.toolUseResult else { return false }
      var changed = false

      for case .toolResult(let toolUseId, _, let isError) in user.content {
        guard let call = calls.removeValue(forKey: toolUseId), !isError else { continue }
        changed = apply(call.name, input: call.input, result: result) || changed
      }

      return changed
    default:
      return false
    }
  }

  private mutating func apply(_ name: String, input: JSONValue, result: JSONValue) -> Bool {
    switch name {
    case "TaskCreate":
      guard let task = result["task"], let id = task["id"]?.string else { return false }
      upsert(TaskItem(id: id, subject: task["subject"]?.string ?? input["subject"]?.string ?? "", description: task["description"]?.string ?? input["description"]?.string ?? "", activeForm: input["activeForm"]?.string, status: .pending, owner: nil, blocks: [], blockedBy: []))
      return true
    case "TaskUpdate":
      guard result["success"]?.bool == true, let id = input["taskId"]?.string, let index = tasks.firstIndex(where: { $0.id == id }) else { return false }

      if input["status"]?.string == "deleted" {
        tasks.remove(at: index)
        return true
      }

      var task = tasks[index]
      task.subject = input["subject"]?.string ?? task.subject
      task.description = input["description"]?.string ?? task.description
      task.activeForm = input["activeForm"]?.string ?? task.activeForm
      task.status = input["status"]?.string.flatMap(TaskItem.Status.init) ?? task.status
      task.owner = input["owner"]?.string ?? task.owner
      task.blocks = merged(task.blocks, input["addBlocks"])
      task.blockedBy = merged(task.blockedBy, input["addBlockedBy"])
      tasks[index] = task
      return true
    case "TaskList":
      guard let listed = result["tasks"]?.array else { return false }
      let previous = Dictionary(tasks.map { ($0.id, $0) }) { first, _ in first }

      tasks = listed.compactMap { entry in
        guard let id = entry["id"]?.string else { return nil }
        let known = previous[id]
        return TaskItem(id: id, subject: entry["subject"]?.string ?? known?.subject ?? "", description: known?.description ?? "", activeForm: known?.activeForm, status: entry["status"]?.string.flatMap(TaskItem.Status.init) ?? known?.status ?? .pending, owner: entry["owner"]?.string, blocks: known?.blocks ?? [], blockedBy: entry["blockedBy"]?.array?.compactMap(\.string) ?? [])
      }
      return true
    case "TaskGet":
      guard let task = result["task"], let id = task["id"]?.string else { return false }
      let known = tasks.first { $0.id == id }
      upsert(TaskItem(id: id, subject: task["subject"]?.string ?? "", description: task["description"]?.string ?? "", activeForm: known?.activeForm, status: task["status"]?.string.flatMap(TaskItem.Status.init) ?? .pending, owner: known?.owner, blocks: task["blocks"]?.array?.compactMap(\.string) ?? [], blockedBy: task["blockedBy"]?.array?.compactMap(\.string) ?? []))
      return true
    default:
      return false
    }
  }

  private mutating func upsert(_ task: TaskItem) {
    guard let index = tasks.firstIndex(where: { $0.id == task.id }) else {
      tasks.append(task)
      return
    }

    tasks[index] = task
  }

  private func merged(_ existing: [String], _ added: JSONValue?) -> [String] {
    let additions = added?.array?.compactMap(\.string) ?? []
    return existing + additions.filter { !existing.contains($0) }
  }
}
