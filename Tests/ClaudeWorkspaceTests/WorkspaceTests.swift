import ClaudeEngine
import Foundation
import Testing
@testable import ClaudeWorkspace

@MainActor
struct WorkspaceTests {
  let root = FileManager.default.temporaryDirectory.appending(path: "claude-workspace-\(UUID().uuidString)")
  var projectsDirectory: URL { root.appending(path: "projects") }
  var recordsDirectory: URL { root.appending(path: "records") }
  var sessionsDirectory: URL { root.appending(path: "sessions") }
  var desktopDirectory: URL { root.appending(path: "desktop") }

  func makeWorkspace() throws -> Workspace {
    let script = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../ClaudeEngineTests/Fixtures/fake_claude.py").standardizedFileURL
    return Workspace(recordsDirectory: recordsDirectory, projectsDirectory: projectsDirectory, sessionsDirectory: sessionsDirectory, desktopSessionsDirectory: desktopDirectory, installation: ClaudeInstallation(executable: script, searchPath: "/usr/bin:/bin"))
  }

  /// Writes a transcript whose lines are the given frames, modified `age` seconds ago.
  func writeTranscript(_ id: String, folder: String, lines: [JSONValue], age: TimeInterval) throws {
    let directory = projectsDirectory.appending(path: folder)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let file = directory.appending(path: "\(id).jsonl")
    let text = try lines.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }.joined(separator: "\n") + "\n"
    try text.write(to: file, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-age)], ofItemAtPath: file.path)
  }

  func message(cwd: String, branch: String = "main") -> JSONValue {
    ["type": "user", "cwd": .string(cwd), "gitBranch": .string(branch), "timestamp": "2026-11-20T19:28:36.261Z", "message": ["role": "user", "content": "hi"]]
  }

  func until(_ condition: () -> Bool) async throws {
    for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(25)) }
    #expect(condition())
  }

  @Test func scansProjectsTitlesAndWorktrees() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    try writeTranscript("a", folder: "-tmp-repo", lines: [["type": "queue-operation", "operation": "enqueue"], message(cwd: "/tmp/repo"), ["type": "last-prompt", "lastPrompt": "Fix it"], ["type": "custom-title", "customTitle": "Old"], ["type": "custom-title", "customTitle": "Bug fix"]], age: 60)
    try writeTranscript("b", folder: "-tmp-repo--claude-worktrees-feat", lines: [message(cwd: "/tmp/repo/.claude/worktrees/feat", branch: "feat"), ["type": "last-prompt", "lastPrompt": "Add feature"]], age: 10)
    try writeTranscript("c", folder: "-tmp-empty", lines: [["type": "queue-operation", "operation": "enqueue"]], age: 5)
    try writeTranscript("d", folder: "-tmp-other", lines: [message(cwd: "/tmp/other")], age: 120)

    let workspace = try makeWorkspace()
    try await workspace.reload()
    let repo = try #require(workspace.projects.first { $0.name == "repo" })
    let a = try #require(workspace.session("a"))
    let b = try #require(workspace.session("b"))

    #expect(Set(workspace.projects.map(\.name)) == ["repo", "other"])
    #expect(Set(repo.sessions.map(\.id)) == ["b", "a"])
    #expect(a.title == "Bug fix")
    #expect(a.gitBranch == "main")
    #expect(abs((a.createdAt?.timeIntervalSince1970 ?? 0) - 1_795_202_916.261) < 0.001)
    #expect(a.worktree == nil)
    #expect(b.title == "Add feature")
    #expect(b.worktree == "feat")
    #expect(b.project === repo)
    #expect(workspace.session("c") == nil)
    #expect(workspace.unreadable.isEmpty)
  }

  @Test func closingIsTheLastRecapElseTheLastReply() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    func reply(_ content: JSONValue, sidechain: Bool = false) -> JSONValue {
      ["type": "assistant", "isSidechain": .bool(sidechain), "message": ["id": "m", "model": "claude", "role": "assistant", "content": content]]
    }
    let wrapUp: JSONValue = ["type": "tool_use", "id": "t", "name": "mcp__ccd_turn__wrap_up", "input": ["recap": "Fixed the login test."]]
    try writeTranscript("a", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo"), reply([["type": "text", "text": "Looking."], wrapUp]), reply([["type": "text", "text": "Also renamed a file."]])], age: 10)
    try writeTranscript("b", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo"), reply([["type": "text", "text": "It is **42**."]]), reply([["type": "text", "text": "Agent notes."]], sidechain: true)], age: 20)
    try writeTranscript("c", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo")], age: 30)
    let stoppedPrompt: JSONValue = ["type": "user", "turnPosition": 1, "message": ["role": "user", "content": "Create hunt.txt"]]
    try writeTranscript("d", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo"), reply([["type": "text", "text": "Four files."]]), stoppedPrompt], age: 40)

    let workspace = try makeWorkspace()
    try await workspace.reload()

    #expect(workspace.session("a")?.closing == "Fixed the login test.")
    #expect(workspace.session("b")?.closing == "It is **42**.")
    #expect(workspace.session("c")?.closing == nil)
    #expect(workspace.session("d")?.closing == nil)
  }

  @Test func historyLoadsOnceAndCanBeRetried() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    try writeTranscript("a", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo")], age: 0)

    let workspace = try makeWorkspace()
    try await workspace.reload()
    let session = try #require(workspace.session("a"))
    let file = try #require(session.transcriptFile)
    try (String(contentsOf: file, encoding: .utf8) + #"{"type":"assistant","message":"not an object"}"# + "\n").write(to: file, atomically: true, encoding: .utf8)

    await #expect(throws: (any Error).self) { try await workspace.loadHistory(session) }

    try writeTranscript("a", folder: "-tmp-repo", lines: [["type": "user", "uuid": "u1", "turnPosition": ["turnIndex": 1], "message": ["role": "user", "content": "Go"]]], age: 0)
    let first = Task { try await workspace.loadHistory(session) }
    let second = Task { try await workspace.loadHistory(session) }
    try await first.value
    try await second.value
    #expect(session.transcript.turns.map { $0.prompt?.text } == ["Go"])

    // Once read, the history is not read again.
    try writeTranscript("a", folder: "-tmp-repo", lines: [], age: 0)
    try await workspace.loadHistory(session)
    #expect(session.transcript.turns.count == 1)
  }

  @Test func releasesHiddenHistoryAndReloadsItOnReturn() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let prompt: JSONValue = ["type": "user", "uuid": "prompt", "cwd": "/tmp/repo", "turnPosition": ["turnIndex": 1], "message": ["role": "user", "content": "Remember this"]]
    try writeTranscript("session", folder: "-tmp-repo", lines: [prompt], age: 0)

    let workspace = try makeWorkspace()
    try await workspace.reload()
    let session = try #require(workspace.session("session"))
    try await workspace.loadHistory(session)
    await workspace.releaseHistory(session)

    #expect(session.transcript.messages.isEmpty)
    #expect(session.firstPrompt == "Remember this")
    #expect(session.lastTurnStatus == .ended)

    workspace.retainHistory(session)
    try await workspace.loadHistory(session)

    #expect(session.transcript.messages.compactMap(\.uuid) == ["prompt"])
  }

  @Test func concurrentOpensShareOneInitializedProcess() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    try writeTranscript("resume", folder: "-tmp-repo", lines: [message(cwd: root.path)], age: 0)

    let workspace = try makeWorkspace()
    try await workspace.reload()
    let session = try #require(workspace.session("resume"))

    async let first = workspace.open(session)
    async let second = workspace.open(session)
    let (firstLive, secondLive) = try await (first, second)

    #expect(firstLive === secondLive)
    #expect(firstLive.initializeInfo != nil)
    await firstLive.close()
  }

  @Test func followsASessionAnotherProcessHasOpen() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let prompt: JSONValue = ["type": "user", "uuid": "u1", "cwd": "/tmp/repo", "turnPosition": ["turnIndex": 1], "message": ["role": "user", "content": "Go"]]
    let reply: JSONValue = ["type": "assistant", "uuid": "a1", "message": ["id": "m1", "role": "assistant", "model": "claude", "content": [["type": "text", "text": "Done"]]]]
    try writeTranscript("a", folder: "-tmp-repo", lines: [prompt], age: 0)

    // A registration whose process is gone does not count.
    try FileManager.default.createDirectory(at: sessionsDirectory, withIntermediateDirectories: true)
    try #"{"pid":999999,"sessionId":"a","status":"busy"}"#.write(to: sessionsDirectory.appending(path: "999999.json"), atomically: true, encoding: .utf8)
    let registration = sessionsDirectory.appending(path: "\(getpid()).json")

    func register(_ status: String) throws {
      try #"{"pid":\#(getpid()),"sessionId":"a","status":"\#(status)","entrypoint":"cli"}"#.write(to: registration, atomically: true, encoding: .utf8)
    }

    let workspace = try makeWorkspace()
    try await workspace.reload()
    let session = try #require(workspace.session("a"))
    await workspace.readOwners()
    #expect(session.owner == nil)

    try register("busy")
    await workspace.readOwners()
    try await workspace.loadHistory(session)
    #expect(session.owner == SessionOwner(pid: getpid(), status: "busy", entrypoint: "cli"))
    #expect(session.transcript.turns.map(\.status) == [.running])
    await #expect(throws: EngineError.openElsewhere(pid: getpid())) { try await workspace.open(session) }

    try writeTranscript("a", folder: "-tmp-repo", lines: [prompt, reply], age: 0)
    await workspace.readOwners()
    #expect(session.transcript.turns.first?.items.count == 1)
    #expect(session.transcript.turns.map(\.status) == [.running])

    try register("idle")
    await workspace.readOwners()
    #expect(session.transcript.turns.map(\.status) == [.ended])

    try FileManager.default.removeItem(at: registration)
    await workspace.readOwners()
    #expect(session.owner == nil)
  }

  @Test func addsASessionAnotherProcessStarts() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    try writeTranscript("a", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo")], age: 60)

    let workspace = try makeWorkspace()
    try await workspace.reload()
    try FileManager.default.createDirectory(at: sessionsDirectory, withIntermediateDirectories: true)
    try #"{"pid":\#(getpid()),"sessionId":"b","status":"idle"}"#.write(to: sessionsDirectory.appending(path: "\(getpid()).json"), atomically: true, encoding: .utf8)

    // Registered before its first message, so there is no transcript to show yet.
    await workspace.readOwners()
    #expect(workspace.session("b") == nil)

    try writeTranscript("b", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo")], age: 0)
    await workspace.readOwners()
    let session = try #require(workspace.session("b"))
    #expect(Set(workspace.projects.first?.sessions.map(\.id) ?? []) == ["b", "a"])
    #expect(session.owner?.pid == getpid())
  }

  /// Writes a subagent of the session `sessionId` in `folder`, with its meta, modified `age` seconds ago.
  func writeAgent(_ id: String, of sessionId: String, folder: String, lines: [JSONValue], meta: String, age: TimeInterval) throws {
    let directory = projectsDirectory.appending(path: "\(folder)/\(sessionId)/subagents")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let file = directory.appending(path: "agent-\(id).jsonl")
    try (lines.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
    try meta.write(to: directory.appending(path: "agent-\(id).meta.json"), atomically: true, encoding: .utf8)

    for path in [file.path, directory.appending(path: "agent-\(id).meta.json").path] {
      try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-age)], ofItemAtPath: path)
    }
  }

  @Test func subagentsNestUnderTheirSessionAndReadFromIt() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let call: JSONValue = ["type": "assistant", "uuid": "m1", "timestamp": "2026-12-03T10:00:01.000Z", "message": ["id": "m1", "role": "assistant", "model": "claude", "content": [["type": "tool_use", "id": "call-1", "name": "Agent", "input": ["description": "Scan", "prompt": "Scan it", "subagent_type": "Explore"]]]]]
    let done: JSONValue = ["type": "user", "uuid": "u2", "toolUseResult": ["status": "completed", "agentId": "a1"], "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "call-1", "content": "Two files"]]]]
    let reply: JSONValue = ["type": "assistant", "uuid": "x2", "isSidechain": true, "message": ["id": "x2", "role": "assistant", "model": "claude", "content": [["type": "text", "text": "Two files."]]]]
    try writeTranscript("s", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo"), call, done], age: 60)
    try writeAgent("a1", of: "s", folder: "-tmp-repo", lines: [["type": "user", "uuid": "x1", "isSidechain": true, "cwd": "/tmp/repo", "message": ["role": "user", "content": "Scan it"]], reply], meta: #"{"agentType":"Explore","description":"Scan","toolUseId":"call-1","spawnDepth":1,"finished":true}"#, age: 30)
    // An agent whose meta names no Agent call has no place in the list.
    try writeAgent("old", of: "s", folder: "-tmp-repo", lines: [["type": "user", "isSidechain": true, "cwd": "/tmp/repo", "message": ["role": "user", "content": "Old"]]], meta: #"{"agentType":"Explore"}"#, age: 30)

    let workspace = try makeWorkspace()
    try await workspace.reload()
    let session = try #require(workspace.session("s"))
    let agent = try #require(workspace.session("agent-a1"))

    #expect(workspace.session("agent-old") == nil)
    #expect(session.children.map(\.id) == ["agent-a1"])
    #expect(agent.parent === session)
    #expect(agent.agent == SessionAgent(toolUseId: "call-1", type: "Explore", isFinished: true))
    #expect(agent.title == "Scan")
    #expect(agent.lastPrompt == "Scan it")
    #expect(agent.closing == "Two files.")
    #expect(!agent.isAgentRunning)

    try await workspace.loadHistory(agent)
    #expect(agent.transcript.turns.map { $0.prompt?.text } == ["Scan it"])
    #expect(agent.agentTask?.status == .completed)

    // The parent stays read while its agent is on screen.
    await workspace.releaseHistory(session)
    #expect(!session.transcript.turns.isEmpty)
    await workspace.releaseHistory(agent)
    #expect(agent.transcript.turns.isEmpty)
    #expect(session.transcript.turns.isEmpty)
  }

  @Test func subagentOfAnOpenSessionAppearsAndFinishesRead() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let prompt: JSONValue = ["type": "user", "isSidechain": true, "cwd": "/tmp/repo", "message": ["role": "user", "content": "Scan it"]]
    try writeTranscript("s", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo")], age: 60)

    let workspace = try makeWorkspace()
    try await workspace.reload()
    try FileManager.default.createDirectory(at: sessionsDirectory, withIntermediateDirectories: true)
    try #"{"pid":\#(getpid()),"sessionId":"s","status":"busy"}"#.write(to: sessionsDirectory.appending(path: "\(getpid()).json"), atomically: true, encoding: .utf8)

    try writeAgent("a1", of: "s", folder: "-tmp-repo", lines: [prompt], meta: #"{"description":"Scan","toolUseId":"call-1","spawnDepth":1}"#, age: 10)
    await workspace.readOwners()
    let agent = try #require(workspace.session("agent-a1"))
    #expect(agent.parent?.id == "s")
    #expect(agent.isAgentRunning)
    #expect(!agent.isUnread)

    try writeAgent("a1", of: "s", folder: "-tmp-repo", lines: [prompt], meta: #"{"description":"Scan","toolUseId":"call-1","spawnDepth":1,"finished":true}"#, age: 0)
    await workspace.readOwners()
    #expect(!agent.isAgentRunning)
    #expect(!agent.isUnread)
  }

  /// Writes a desktop app session file; times are seconds before now.
  func writeDesktop(_ id: String, focused: TimeInterval?, turnEnded: TimeInterval?, spawnedFrom: String? = nil) throws {
    let folder = desktopDirectory.appending(path: "account/org")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let now = Date.now.timeIntervalSince1970 * 1000
    var entry: [String: JSONValue] = ["sessionId": .string("local_\(id)"), "cliSessionId": .string(id)]
    if let focused { entry["lastFocusedAt"] = .number(now - focused * 1000) }
    if let turnEnded { entry["lastTurnEdgeAt"] = .number(now - turnEnded * 1000) }
    if let spawnedFrom { entry["spawnedFrom"] = ["sessionId": .string("local_\(spawnedFrom)"), "sideSession": true] }
    try JSONEncoder().encode(JSONValue.object(entry)).write(to: folder.appending(path: "local_\(id).json"))
  }

  @Test func unreadFollowsTheDesktopAppAndThisApp() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    for id in ["watched", "left", "never", "shown", "local"] {
      try writeTranscript(id, folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo")], age: 0)
    }

    // "watched" ended while on screen, then "left" was focused, ended later, and "shown" took over before that.
    try writeDesktop("watched", focused: 100, turnEnded: 90)
    try writeDesktop("left", focused: 80, turnEnded: 50)
    try writeDesktop("shown", focused: 60, turnEnded: 10)
    try writeDesktop("never", focused: nil, turnEnded: 30)

    let workspace = try makeWorkspace()
    try await workspace.reload()
    await workspace.readDesktop()
    let unread = { (id: String) in workspace.session(id)?.isUnread }

    #expect(unread("watched") == false)
    #expect(unread("left") == true)
    #expect(unread("never") == true)
    #expect(unread("shown") == false)
    #expect(unread("local") == false)

    let left = try #require(workspace.session("left"))
    try workspace.markRead(left)
    #expect(!left.isUnread)

    let reloaded = try makeWorkspace()
    try await reloaded.reload()
    await reloaded.readDesktop()
    #expect(reloaded.session("left")?.isUnread == false)
    #expect(reloaded.session("never")?.isUnread == true)
  }

  @Test func desktopSubsessionsNestUnderTheirParent() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    try writeTranscript("main", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo")], age: 10)
    try writeTranscript("side", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo")], age: 0)
    try writeTranscript("other", folder: "-tmp-other", lines: [message(cwd: "/tmp/other")], age: 0)
    try writeDesktop("main", focused: nil, turnEnded: nil)
    try writeDesktop("side", focused: nil, turnEnded: nil, spawnedFrom: "main")
    try writeDesktop("other", focused: nil, turnEnded: nil, spawnedFrom: "main")

    let workspace = try makeWorkspace()
    try await workspace.reload()
    #expect(workspace.session("side")?.parent == nil)

    await workspace.readDesktop()
    let main = try #require(workspace.session("main"))
    let repo = try #require(main.project)
    let other = try #require(workspace.session("other")?.project)

    #expect(workspace.session("side")?.parent === main)
    #expect(Set(main.children.map(\.id)) == ["side", "other"])
    #expect(repo.rootSessions.map(\.id) == ["main"])
    // A subsession in another folder still lists at the top of its own project.
    #expect(other.rootSessions.map(\.id) == ["other"])
  }

  @Test func cyclicDesktopParentsLeaveSessionsVisible() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    try writeTranscript("main", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo")], age: 0)
    try writeTranscript("side", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo")], age: 0)
    try writeDesktop("main", focused: nil, turnEnded: nil, spawnedFrom: "side")
    try writeDesktop("side", focused: nil, turnEnded: nil, spawnedFrom: "main")

    let workspace = try makeWorkspace()
    try await workspace.reload()
    await workspace.readDesktop()

    let project = try #require(workspace.projects.first)
    #expect(Set(project.rootSessions.map(\.id)) == ["main", "side"])
    #expect(project.sessions.allSatisfy { $0.children.isEmpty })
  }

  @Test func scratchFoldersShareOneProject() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    try writeTranscript("a", folder: "-x-scratch-2026-11-26-0b4522", lines: [message(cwd: "/x/scratch-workspaces/0dd2/66ea/scratch-2026-11-26-0b4522")], age: 10)
    try writeTranscript("b", folder: "-y-scratch-2026-11-06-eeaecd", lines: [message(cwd: "/y/scratch-2026-11-06-eeaecd")], age: 0)
    try writeTranscript("c", folder: "-tmp-scratch-pad", lines: [message(cwd: "/tmp/scratch-pad")], age: 0)

    let workspace = try makeWorkspace()
    try await workspace.reload()
    let scratch = try #require(workspace.projects.first { $0.isScratch })

    #expect(scratch.name == "Scratch")
    #expect(scratch.path == workspace.scratchDirectory)
    #expect(Set(scratch.sessions.map(\.id)) == ["b", "a"])
    #expect(workspace.session("c")?.project?.isScratch == false)

    let started = try await workspace.start(in: workspace.scratchDirectory)
    defer { Task { try? await workspace.close(started) } }

    #expect(started.workingDirectory.deletingLastPathComponent().standardizedFileURL == workspace.scratchDirectory)
    #expect(started.workingDirectory.lastPathComponent.wholeMatch(of: /scratch-\d{4}-\d{2}-\d{2}-[0-9a-f]{6}/) != nil)
    #expect(started.project === scratch)
  }

  @Test func recordsSurviveReload() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    try writeTranscript("a", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo"), ["type": "custom-title", "customTitle": "From CLI"]], age: 0)

    let first = try makeWorkspace()
    try await first.reload()
    let session = try #require(first.session("a"))
    try first.rename(session, to: "Mine")
    try first.setArchived(session, true)
    try first.setPinned(session, true)

    let second = try makeWorkspace()
    try await second.reload()
    let reloaded = try #require(second.session("a"))

    #expect(reloaded.title == "Mine")
    #expect(reloaded.isArchived)
    #expect(reloaded.isPinned)
    try second.rename(reloaded, to: nil)
    try second.setPinned(reloaded, false)
    #expect(reloaded.title == "From CLI")

    let third = try makeWorkspace()
    try await third.reload()
    #expect(third.session("a")?.isPinned == false)
  }

  @Test func subsessionLinksToParentAndRuns() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let repo = root.appending(path: "repo")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try writeTranscript("parent", folder: "-repo", lines: [message(cwd: repo.path)], age: 0)

    let workspace = try makeWorkspace()
    try await workspace.reload()
    let parent = try #require(workspace.session("parent"))
    let child = try await workspace.start(in: repo, parent: parent)
    let live = try #require(child.live)

    #expect(child.parent === parent)
    #expect(parent.children.map(\.id) == [child.id])
    #expect(parent.project?.sessions.count == 2)
    #expect(parent.project?.rootSessions.map(\.id) == ["parent"])

    try await live.send("hello")
    try await until { child.transcript.turns.first?.status == .completed }
    #expect(child.transcript.turns.first?.result?.result == "echo: hello")

    // The child's transcript appears once the CLI writes it; the link comes back from records.
    try writeTranscript(child.id, folder: "-repo", lines: [message(cwd: repo.path)], age: 0)
    let fresh = try makeWorkspace()
    try await fresh.reload()
    #expect(fresh.session(child.id)?.parent?.id == "parent")

    await live.close()
    try await until { !live.isRunning }
  }

  @Test func openLoadsHistoryThenAppendsLiveTurns() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let repo = root.appending(path: "repo")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try writeTranscript("a", folder: "-repo", lines: [
      ["type": "user", "cwd": .string(repo.path), "turnPosition": ["turnIndex": 1], "turnOrigin": "human", "message": ["role": "user", "content": "Earlier"]],
      ["type": "assistant", "message": ["id": "m1", "model": "claude-test", "role": "assistant", "content": [["type": "text", "text": "Earlier reply"]]]]
    ], age: 0)

    let workspace = try makeWorkspace()
    try await workspace.reload()
    let session = try #require(workspace.session("a"))
    let live = try await workspace.open(session)

    #expect(session.transcript.turns.map(\.status) == [.ended])
    #expect(!session.isUnread)
    try await live.send("again")
    try await until { session.transcript.turns.last?.status == .completed }
    #expect(session.transcript.turns.count == 2)
    #expect(session.transcript.turns.first?.prompt?.text == "Earlier")
    #expect(session.isUnread)
    try workspace.markRead(session)
    #expect(!session.isUnread)

    await live.close()
  }

  @Test func openSeedsTheTaskListFromHistory() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let repo = root.appending(path: "repo")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try writeTranscript("a", folder: "-repo", lines: [
      ["type": "user", "cwd": .string(repo.path), "turnPosition": ["turnIndex": 1], "message": ["role": "user", "content": "Plan it"]],
      ["type": "assistant", "message": ["id": "m1", "model": "claude-test", "role": "assistant", "content": [["type": "tool_use", "id": "t1", "name": "TaskCreate", "input": ["subject": "Write tests", "description": "Cover the reducer", "activeForm": "Writing tests"]]]]],
      ["type": "user", "toolUseResult": ["task": ["id": "1", "subject": "Write tests"]], "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "t1", "content": "Task #1 created"]]]],
      ["type": "assistant", "message": ["id": "m2", "model": "claude-test", "role": "assistant", "content": [["type": "tool_use", "id": "t2", "name": "TaskUpdate", "input": ["taskId": "1", "status": "in_progress"]]]]],
      ["type": "user", "toolUseResult": ["success": true, "taskId": "1"], "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "t2", "content": "Updated task #1"]]]]
    ], age: 0)

    let workspace = try makeWorkspace()
    try await workspace.reload()
    let session = try #require(workspace.session("a"))
    let live = try await workspace.open(session)

    #expect(live.taskList.tasks.map(\.subject) == ["Write tests"])
    #expect(live.taskList.tasks.first?.status == .inProgress)
    #expect(live.taskList.tasks.first?.activeForm == "Writing tests")

    await live.close()
  }

  @Test func closingABlankSessionForgetsIt() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let repo = root.appending(path: "repo")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try writeTranscript("parent", folder: "-repo", lines: [message(cwd: repo.path)], age: 0)

    let workspace = try makeWorkspace()
    try await workspace.reload()
    let parent = try #require(workspace.session("parent"))
    let blank = try await workspace.start(in: repo, parent: parent)
    let used = try await workspace.start(in: repo, parent: parent)
    let records = { try String(contentsOf: workspace.recordsURL, encoding: .utf8) }

    try await used.live?.send("hello")
    try await until { used.transcript.turns.first?.status == .completed }
    #expect(try records().contains(blank.id))

    try await workspace.close(blank)
    try await workspace.close(used)

    #expect(blank.live?.isRunning == false)
    #expect(used.live?.isRunning == false)
    #expect(workspace.session(blank.id) == nil)
    #expect(workspace.session(used.id) === used)
    #expect(parent.children.map(\.id) == [used.id])
    #expect(!(try records().contains(blank.id)))
    #expect(try records().contains(used.id))

    // A reload keeps the used session, whose transcript the fake CLI never writes, and does not bring the blank one back.
    try await workspace.reload()
    #expect(workspace.session(blank.id) == nil)
    #expect(workspace.projects.first?.sessions.map(\.id).sorted() == ["parent", used.id].sorted())
  }

  @Test func failedStartLeavesNoSession() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let workspace = Workspace(recordsDirectory: recordsDirectory, projectsDirectory: projectsDirectory, sessionsDirectory: sessionsDirectory, installation: ClaudeInstallation(executable: root.appending(path: "missing"), searchPath: "/usr/bin:/bin"))

    await #expect(throws: (any Error).self) { try await workspace.start(in: FileManager.default.temporaryDirectory) }
    #expect(workspace.projects.isEmpty)
  }

  @Test func failedRecordSaveLeavesNoSession() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try Data().write(to: recordsDirectory)

    let workspace = try makeWorkspace()
    let directory = FileManager.default.temporaryDirectory
    await #expect(throws: (any Error).self) {
      try await workspace.start(in: directory, settings: SessionSettings(effort: "high"))
    }

    try FileManager.default.removeItem(at: recordsDirectory)
    let session = try await workspace.start(in: directory)
    #expect(workspace.projects.flatMap(\.sessions).map(\.id) == [session.id])
    try await workspace.close(session)
  }

  @Test func followsExternalOwnerOfLocallyStartedSession() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let workspace = try makeWorkspace()
    let directory = FileManager.default.temporaryDirectory
    let session = try await workspace.start(in: directory)
    let live = try #require(session.live)

    try await live.send("local prompt")
    try await until { session.transcript.turns.first?.status == .completed }
    try await workspace.close(session)
    try await until { !live.isRunning }

    try writeTranscript(session.id, folder: "project", lines: [message(cwd: directory.path), ["type": "last-prompt", "lastPrompt": "external prompt"]], age: 0)
    try FileManager.default.createDirectory(at: sessionsDirectory, withIntermediateDirectories: true)
    let owner: JSONValue = ["pid": .number(Double(ProcessInfo.processInfo.processIdentifier)), "sessionId": .string(session.id), "status": "idle"]
    try owner.encoded().write(to: sessionsDirectory.appending(path: "owner.json"))

    await workspace.readOwners()
    #expect(session.owner != nil)
    #expect(session.transcriptFile != nil)
    #expect(session.lastPrompt == "external prompt")
  }

  @Test func streamingHoldsTheReplyUntilTheTranscriptHasIt() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let workspace = try makeWorkspace()
    let session = try await workspace.start(in: FileManager.default.temporaryDirectory)
    let live = try #require(session.live)

    try await live.send("stream")
    try await until { live.streaming.blocks == [.text("par")] }
    let partialRevision = session.transcriptRevision
    #expect(session.transcript.messages.allSatisfy { if case .assistant = $0.kind { false } else { true } })

    try await until { session.transcript.turns.first?.status == .completed }
    #expect(session.transcriptRevision > partialRevision)
    #expect(live.streaming.blocks.isEmpty)
    #expect(session.transcript.markdown().contains("partial"))

    await live.close()
  }

  @Test func firstPromptTitlesANewSession() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let workspace = try makeWorkspace()
    let session = try await workspace.start(in: FileManager.default.temporaryDirectory)
    let live = try #require(session.live)

    try await live.send("fix the login test")
    try await until { session.customTitle == "Title for fix the login test" }
    try await until { session.transcript.turns.first?.status == .completed }

    // Later prompts keep the first title.
    try await live.send("and the signup test")
    try await until { session.transcript.turns.count == 2 && session.transcript.turns[1].status == .completed }
    #expect(session.title == "Title for fix the login test")
    #expect(live.issues.isEmpty)

    await live.close()
  }

  @Test func sessionRenamedHereGetsNoGeneratedTitle() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let workspace = try makeWorkspace()
    let session = try await workspace.start(in: FileManager.default.temporaryDirectory)
    let live = try #require(session.live)

    try workspace.rename(session, to: "Mine")
    try await live.send("fix the login test")
    try await until { session.transcript.turns.first?.status == .completed }
    #expect(session.customTitle == nil)
    #expect(session.title == "Mine")

    await live.close()
  }

  @Test func activityFollowsTaskSummaryAndClearsWithTheTurn() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let workspace = try makeWorkspace()
    let session = try await workspace.start(in: FileManager.default.temporaryDirectory)
    let live = try #require(session.live)

    #expect(live.activity == nil)
    try await live.send("summary")
    try await until { live.activity == "Reading the docs" }
    #expect(session.transcript.turns.first?.status == .running)

    // The fake CLI sends no clearing frame, so the result alone ends the activity.
    try await until { session.transcript.turns.first?.status == .completed }
    #expect(live.activity == nil)

    await live.close()
  }

  @Test func settingsAreKnownBeforeTheFirstTurnAndFollowPicks() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let workspace = try makeWorkspace()
    let session = try await workspace.start(in: FileManager.default.temporaryDirectory)
    let live = try #require(session.live)

    #expect(live.model == "claude-test")
    #expect(live.modelInfo?.value == "default")
    #expect(live.effort == "medium")
    #expect(live.permissionMode == .default)
    #expect(!live.fastMode)
    #expect(session.settings == SessionSettings())

    try await live.setModel("small")
    try await live.setEffort("high")
    try await live.setPermissionMode(.plan)
    try await live.setFastMode(true)

    #expect(live.model == "claude-small")
    #expect(live.modelInfo?.displayName == "Small")
    #expect(live.effort == "high")
    #expect(live.permissionMode == .plan)
    #expect(live.fastMode)
    #expect(session.settings == SessionSettings(model: "small", effort: "high", permissionMode: .plan, fastMode: true))

    // A refused pick throws and leaves the value where it was.
    await #expect(throws: EngineError.self) { try await live.setPermissionMode(.bypassPermissions) }
    await #expect(throws: EngineError.self) { try await live.setModel("ghost") }
    #expect(live.permissionMode == .plan)
    #expect(live.model == "claude-small")
    #expect(session.settings.model == "small")

    // The first turn's init frame agrees with what was read before it.
    try await live.send("hello")
    try await until { session.transcript.turns.first?.status == .completed }
    #expect(live.model == "claude-small")
    #expect(live.permissionMode == .plan)

    await live.close()
  }

  @Test func settingsAreSavedAndPassedOnEveryLaunch() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let repo = root.appending(path: "repo")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)

    let workspace = try makeWorkspace()
    let picks = SessionSettings(model: "small", effort: "high", permissionMode: .plan, fastMode: true)
    let session = try await workspace.start(in: repo, settings: picks)
    let live = try #require(session.live)

    // The fake CLI takes the model, effort and mode from its launch flags; fast mode is applied after `initialize`.
    #expect(live.model == "claude-small")
    #expect(live.effort == "high")
    #expect(live.permissionMode == .plan)
    #expect(live.fastMode)
    #expect(try await live.engine.settings()["effective"]?["fastMode"] == true)
    #expect(session.settings == picks)

    try await live.setEffort("low")
    try await live.send("permission")
    try await until { !live.pendingPermissions.isEmpty }
    let request = try #require(live.pendingPermissions.first)
    live.respond(to: request, with: .allow(updatedPermissions: request.suggestions))
    try await until { session.transcript.turns.first?.status == .completed }
    await live.close()
    try await until { !live.isRunning }

    // A new workspace reads the picks back from records.json and a resume launches with them.
    try writeTranscript(session.id, folder: "-repo", lines: [message(cwd: repo.path)], age: 0)
    let fresh = try makeWorkspace()
    try await fresh.reload()
    let reloaded = try #require(fresh.session(session.id))
    let saved = SessionSettings(model: "small", effort: "low", permissionMode: .acceptEdits, fastMode: true)

    #expect(reloaded.settings == saved)

    let resumed = try await fresh.open(reloaded)

    #expect(resumed.model == "claude-small")
    #expect(resumed.effort == "low")
    #expect(resumed.permissionMode == .acceptEdits)
    #expect(resumed.fastMode)
    #expect(reloaded.settings == saved)

    await resumed.close()
  }

  /// A scratch folder holding `notes.md` and `src/app.js`, and its session's transcript and one subagent, written as the CLI writes them:
  /// the real path as `cwd`, slashes unescaped.
  func writeScratchSession(_ id: String, in workspace: Workspace) throws -> URL {
    let files = FileManager.default
    let folder = workspace.scratchDirectory.appending(path: "scratch-2026-12-08-a1b2c3")
    try files.createDirectory(at: folder.appending(path: "src"), withIntermediateDirectories: true)
    try "# Notes".write(to: folder.appending(path: "notes.md"), atomically: true, encoding: .utf8)
    try "let app = 1".write(to: folder.appending(path: "src/app.js"), atomically: true, encoding: .utf8)
    let real = URL(filePath: String(cString: realpath(folder.path, nil)))
    let directory = projectsDirectory.appending(path: Workspace.transcriptFolderName(real.path))
    try files.createDirectory(at: directory.appending(path: "\(id)/subagents"), withIntermediateDirectories: true)
    try files.createDirectory(at: directory.appending(path: "memory"), withIntermediateDirectories: true)
    let prompt = #"{"type":"user","cwd":"\#(real.path)","timestamp":"2026-12-08T10:00:00.000Z","message":{"role":"user","content":"Quote \"cwd\":\"\#(real.path)\" as is"}}"#
    try (prompt + "\n").write(to: directory.appending(path: "\(id).jsonl"), atomically: true, encoding: .utf8)
    try (#"{"type":"user","isSidechain":true,"cwd":"\#(real.path)/src","message":{"role":"user","content":"Scan"}}"# + "\n").write(to: directory.appending(path: "\(id)/subagents/agent-x.jsonl"), atomically: true, encoding: .utf8)
    return real
  }

  @Test func movingAScratchSessionTakesItsFilesAndTranscriptToTheFolder() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let files = FileManager.default
    let workspace = try makeWorkspace()
    let scratch = try writeScratchSession("s", in: workspace)
    let destination = root.appending(path: "dest")
    try files.createDirectory(at: destination, withIntermediateDirectories: true)
    try await workspace.reload()
    let session = try #require(workspace.session("s"))
    let oldDirectory = try #require(session.transcriptFile?.deletingLastPathComponent())
    #expect(session.project?.isScratch == true)

    try await workspace.move(session, to: destination)

    let real = URL(filePath: String(cString: realpath(destination.path, nil)), directoryHint: .isDirectory)
    let directory = projectsDirectory.appending(path: Workspace.transcriptFolderName(real.path))
    let transcript = try String(contentsOf: directory.appending(path: "s.jsonl"), encoding: .utf8)
    #expect(try String(contentsOf: destination.appending(path: "src/app.js"), encoding: .utf8) == "let app = 1")
    #expect(files.fileExists(atPath: destination.appending(path: "notes.md").path))
    #expect(!files.fileExists(atPath: scratch.path))
    #expect(!files.fileExists(atPath: oldDirectory.path))
    #expect(transcript.contains(#""cwd":"\#(real.path)""#))
    #expect(transcript.contains(#"Quote \"cwd\":\"\#(scratch.path)\" as is"#))
    #expect(try String(contentsOf: directory.appending(path: "s/subagents/agent-x.jsonl"), encoding: .utf8).contains(#""cwd":"\#(real.path)/src""#))
    #expect(session.project?.path == real.standardizedFileURL)
    #expect(session.transcriptFile?.path == directory.appending(path: "s.jsonl").path)

    let reloaded = try makeWorkspace()
    try await reloaded.reload()
    #expect(reloaded.session("s")?.project?.path == real.standardizedFileURL)
    #expect(reloaded.projects.allSatisfy { !$0.isScratch })
  }

  @Test func movingOntoATakenNameMovesNothing() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let files = FileManager.default
    let workspace = try makeWorkspace()
    let scratch = try writeScratchSession("s", in: workspace)
    let destination = root.appending(path: "dest")
    try files.createDirectory(at: destination.appending(path: "src"), withIntermediateDirectories: true)
    try await workspace.reload()
    let session = try #require(workspace.session("s"))
    let transcript = try #require(session.transcriptFile)

    await #expect(throws: EngineError.self) { try await workspace.move(session, to: destination) }

    #expect(files.fileExists(atPath: scratch.appending(path: "notes.md").path))
    #expect(!files.fileExists(atPath: destination.appending(path: "notes.md").path))
    #expect(files.fileExists(atPath: transcript.path))
    #expect(session.project?.isScratch == true)
  }

  @Test func closingASessionThatNeverRanRemovesItsEmptyScratchFolder() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let workspace = try makeWorkspace()
    let empty = try await workspace.start(in: workspace.scratchDirectory)
    let used = try await workspace.start(in: workspace.scratchDirectory)
    try "kept".write(to: used.workingDirectory.appending(path: "a.txt"), atomically: true, encoding: .utf8)

    try await workspace.close(empty)
    try await workspace.close(used)

    #expect(!FileManager.default.fileExists(atPath: empty.workingDirectory.path))
    #expect(FileManager.default.fileExists(atPath: used.workingDirectory.appending(path: "a.txt").path))
  }

  @Test func transcriptFolderNamesFollowTheCLI() {
    #expect(Workspace.transcriptFolderName("/Users/j/Library/Application Support/Theseus/Scratch/scratch-2026-12-08-a1b2c3") == "-Users-j-Library-Application-Support-Theseus-Scratch-scratch-2026-12-08-a1b2c3")
    #expect(Workspace.transcriptFolderName("/tmp/café😀") == "-tmp-caf---")
    // From the CLI's own function, run in node.
    #expect(Workspace.transcriptFolderName("/" + String(repeating: "a", count: 250) + "/é😀") == "-" + String(repeating: "a", count: 199) + "-ltwk50")
  }

  @Test func blankSessionWithoutPicksLeavesNoRecord() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let workspace = try makeWorkspace()
    let session = try await workspace.start(in: FileManager.default.temporaryDirectory)

    #expect(!FileManager.default.fileExists(atPath: workspace.recordsURL.path))
    try await session.live?.setPermissionMode(.acceptEdits)
    #expect(try String(contentsOf: workspace.recordsURL, encoding: .utf8).contains("acceptEdits"))

    try await workspace.close(session)
    #expect(!(try String(contentsOf: workspace.recordsURL, encoding: .utf8).contains(session.id)))
  }

  @Test func recordOfASessionThatNeverRanIsPrunedOnReload() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let repo = root.appending(path: "repo")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try writeTranscript("kept", folder: "-repo", lines: [message(cwd: repo.path)], age: 0)

    // An app that quits closes the process without telling the workspace.
    let first = try makeWorkspace()
    try await first.reload()
    try first.rename(try #require(first.session("kept")), to: "Mine")
    let blank = try await first.start(in: repo, settings: SessionSettings(effort: "high"))
    await blank.live?.engine.close()
    #expect(try String(contentsOf: first.recordsURL, encoding: .utf8).contains(blank.id))

    let second = try makeWorkspace()
    try await second.reload()
    let records = try String(contentsOf: second.recordsURL, encoding: .utf8)

    #expect(!records.contains(blank.id))
    #expect(second.session("kept")?.title == "Mine")

    // A session that is live keeps its record through a reload, transcript or not.
    let live = try await second.start(in: repo, settings: SessionSettings(effort: "low"))
    try await second.reload()
    #expect(live.settings.effort == "low")
    #expect(try String(contentsOf: second.recordsURL, encoding: .utf8).contains(live.id))
    try await second.close(live)
  }

  @Test func pickInFlightDoesNotBringBackAClosedBlankSession() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let workspace = try makeWorkspace()
    let session = try await workspace.start(in: FileManager.default.temporaryDirectory)
    let live = try #require(session.live)

    // The fake CLI answers the context read 0.3 seconds late, so the pick is still waiting on it when the session closes.
    let pick = Task { try await live.setModel("small") }
    try await Task.sleep(for: .milliseconds(100))
    try await workspace.close(session)
    _ = await pick.result

    #expect(workspace.session(session.id) == nil)
    #expect(!FileManager.default.fileExists(atPath: workspace.recordsURL.path))
  }

  @Test func agentsLeftRunningStopWhenTheProcessExits() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let workspace = try makeWorkspace()
    let session = try await workspace.start(in: FileManager.default.temporaryDirectory)
    let live = try #require(session.live)

    try await live.send("orphan")
    try await until { !live.isRunning }

    #expect(session.transcript.tasks.map(\.status) == [.stopped])
    #expect(session.transcript.turns.map(\.status) == [.ended])
  }

  @Test func contextUsageIsReadAtLaunchAndAfterEachTurn() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let workspace = try makeWorkspace()
    let session = try await workspace.start(in: FileManager.default.temporaryDirectory)
    let live = try #require(session.live)

    try await until { live.contextUsage?.totalTokens == 120 }
    #expect(live.contextUsage?.maxTokens == 200_000)

    try await live.send("hello")
    try await until { live.contextUsage?.totalTokens == 1120 }
    try await live.send("again")
    try await until { live.contextUsage?.totalTokens == 2120 }
    #expect(live.issues.isEmpty)

    await live.close()
  }

  @Test func permissionModeFollowsTheCLI() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let workspace = try makeWorkspace()
    let session = try await workspace.start(in: FileManager.default.temporaryDirectory)
    let live = try #require(session.live)

    try await live.send("permission")
    try await until { !live.pendingPermissions.isEmpty }
    let request = try #require(live.pendingPermissions.first)

    // Allowing with the CLI's suggestions is "allow all edits this session": the CLI moves to acceptEdits itself.
    live.respond(to: request, with: .allow(updatedPermissions: request.suggestions))
    try await until { live.permissionMode == .acceptEdits }
    #expect(session.settings.permissionMode == .acceptEdits)

    try await until { session.transcript.turns.first?.status == .completed }
    try await live.send("plan")
    try await until { !live.pendingPermissions.isEmpty }
    live.respond(to: try #require(live.pendingPermissions.first), with: .approvePlan(continuingIn: .default))
    try await until { live.permissionMode == .default }
    #expect(session.settings.permissionMode == .default)

    await live.close()
  }

  @Test func permissionPromptWaitsForResponse() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: projectsDirectory, withIntermediateDirectories: true)

    let workspace = try makeWorkspace()
    try await workspace.reload()
    let session = try await workspace.start(in: FileManager.default.temporaryDirectory)
    let live = try #require(session.live)

    try await live.send("permission")
    try await until { !live.pendingPermissions.isEmpty }
    #expect(live.state == .requiresAction)
    #expect(live.pendingPermissions.first?.toolName == "Bash")

    live.respond(to: try #require(live.pendingPermissions.first), with: .allow())
    try await until { session.transcript.turns.first?.status == .completed }
    #expect(live.pendingPermissions.isEmpty)

    await live.close()
  }
}

/// Scans the real `~/.claude/projects` without changing it. Opt in with CLAUDE_ENGINE_LIVE=1.
@MainActor @Suite(.enabled(if: ProcessInfo.processInfo.environment["CLAUDE_ENGINE_LIVE"] == "1"))
struct LiveWorkspaceTests {
  @Test func scansRealProjects() async throws {
    let records = FileManager.default.temporaryDirectory.appending(path: "claude-workspace-live-\(UUID().uuidString)")
    let workspace = Workspace(recordsDirectory: records)
    let clock = ContinuousClock()
    let elapsed = try await clock.measure { try await workspace.reload() }
    let sessions = workspace.projects.flatMap(\.sessions)

    print("Scanned \(sessions.count) sessions in \(workspace.projects.count) projects in \(elapsed)")
    #expect(!workspace.projects.isEmpty)
    #expect(workspace.unreadable.isEmpty)
  }

  /// Launches the real CLI and changes its settings without running a turn, so it uses no quota.
  @Test func realSessionReportsAndTakesSettings() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "claude-workspace-live-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root.appending(path: "repo"), withIntermediateDirectories: true)
    let workspace = Workspace(recordsDirectory: root.appending(path: "records"), projectsDirectory: root.appending(path: "projects"))
    let session = try await workspace.start(in: root.appending(path: "repo"), settings: SessionSettings(model: "haiku", effort: "low", permissionMode: .plan))
    let live = try #require(session.live)

    #expect(live.model?.contains("haiku") == true)
    #expect(live.modelInfo?.value == "haiku")
    #expect(live.effort == "low")
    #expect(live.permissionMode == .plan)
    #expect(!live.fastMode)

    try await live.setPermissionMode(.acceptEdits)
    try await live.setEffort("medium")
    #expect(live.permissionMode == .acceptEdits)
    #expect(live.effort == "medium")
    await #expect(throws: EngineError.self) { try await live.setPermissionMode(.bypassPermissions) }
    #expect(live.permissionMode == .acceptEdits)

    for _ in 0..<200 where live.contextUsage == nil { try await Task.sleep(for: .milliseconds(50)) }
    #expect((live.contextUsage?.maxTokens ?? 0) > 0)
    #expect(session.settings == SessionSettings(model: "haiku", effort: "medium", permissionMode: .acceptEdits))
    print("Live settings: \(live.model ?? "nil"), \(live.effort ?? "nil"), \(live.permissionMode?.rawValue ?? "nil"), context \(live.contextUsage?.totalTokens ?? 0) of \(live.contextUsage?.maxTokens ?? 0), issues \(live.issues)")
    #expect(live.issues.isEmpty)
    try await workspace.close(session)
  }

  @Test func loadsEveryRealHistory() async throws {
    let workspace = Workspace(recordsDirectory: FileManager.default.temporaryDirectory.appending(path: "claude-workspace-live-\(UUID().uuidString)"))
    try await workspace.reload()
    let sessions = workspace.projects.flatMap(\.sessions)
    var failures: [String] = []
    var turns = 0
    let elapsed = await ContinuousClock().measure {
      for session in sessions {
        do {
          try await workspace.loadHistory(session)
          turns += session.transcript.turns.count
        } catch {
          failures.append(error.localizedDescription)
        }
      }
    }

    print("Loaded \(sessions.count) histories with \(turns) turns in \(elapsed)")
    for failure in failures.prefix(5) { print(failure.prefix(300)) }
    #expect(failures.isEmpty)
  }
}
