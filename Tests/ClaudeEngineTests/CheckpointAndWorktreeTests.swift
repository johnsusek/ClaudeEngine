import Foundation
import Testing
@testable import ClaudeEngine

struct FileChangeTests {
  @Test func previewsWriteAndEdit() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let existing = directory.appending(path: "a.txt").path
    try "one two one".write(toFile: existing, atomically: true, encoding: .utf8)
    let fresh = directory.appending(path: "b.txt").path

    func request(_ tool: String, _ input: JSONValue) throws -> PermissionRequest {
      try PermissionRequest(requestId: "r", request: ["tool_name": .string(tool), "input": input])
    }

    #expect(try request("Write", ["file_path": .string(fresh), "content": "new"]).fileChange() == FileChange(path: fresh, original: nil, proposed: "new"))
    #expect(try request("Edit", ["file_path": .string(existing), "old_string": "one", "new_string": "1"]).fileChange()?.proposed == "1 two one")
    #expect(try request("Edit", ["file_path": .string(existing), "old_string": "one", "new_string": "1", "replace_all": true]).fileChange()?.proposed == "1 two 1")
    #expect(try request("Edit", ["file_path": .string(existing), "old_string": "missing", "new_string": "x"]).fileChange() == nil)
    #expect(try request("Bash", ["command": "ls"]).fileChange() == nil)
  }

  @Test func optionsCoverCheckpointsAndWorktrees() {
    var options = SessionOptions(workingDirectory: URL(filePath: "/tmp"))
    options.resume = "s1"
    options.resumeSessionAt = "m9"
    options.worktree = .named("feature")
    options.replayUserMessages = true
    options.enableFileCheckpointing = true
    let arguments = options.arguments(permissionPrompts: false).joined(separator: " ")

    #expect(arguments.contains("--resume s1 --resume-session-at m9"))
    #expect(arguments.contains("--replay-user-messages --worktree feature"))
    #expect(options.environment(searchPath: "/bin")["CLAUDE_CODE_ENABLE_SDK_FILE_CHECKPOINTING"] == "true")
    #expect(options.environment(searchPath: "/bin")["CLAUDE_CODE_EMIT_SESSION_STATE_EVENTS"] == "1")
    options.worktree = .automatic
    #expect(options.arguments(permissionPrompts: false).last == "--worktree")
  }
}

struct WorktreeTests {
  func git(_ arguments: String, in directory: URL) throws {
    let process = Process()
    process.executableURL = URL(filePath: "/bin/sh")
    process.arguments = ["-c", "git " + arguments]
    process.currentDirectoryURL = directory
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    #expect(process.terminationStatus == 0, "git \(arguments)")
  }

  @Test func listsAndRemovesClaudeWorktrees() async throws {
    let repository = FileManager.default.temporaryDirectory.appending(path: "repo-\(UUID().uuidString)").resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: repository) }
    try git("init -q && git -c user.name=t -c user.email=t@t commit -q --allow-empty -m init", in: repository)
    try git("worktree add -q .claude/worktrees/probe -b worktree-probe", in: repository)
    try git("worktree lock --reason 'claude session probe (pid 999999 start now)' .claude/worktrees/probe", in: repository)
    try git("worktree add -q ../other-\(repository.lastPathComponent) -b other", in: repository)
    defer { try? FileManager.default.removeItem(at: repository.deletingLastPathComponent().appending(path: "other-\(repository.lastPathComponent)")) }

    let worktrees = try await ClaudeWorktree.list(in: repository)
    let probe = try #require(worktrees.first)

    #expect(worktrees.count == 1)
    #expect(probe.name == "probe")
    #expect(probe.branch == "worktree-probe")
    #expect(probe.lockReason?.contains("pid 999999") == true)
    #expect(!probe.isInUse)

    try await probe.remove(from: repository, deletingBranch: true)
    #expect(try await ClaudeWorktree.list(in: repository).isEmpty)
    await #expect(throws: EngineError.self) { try await probe.remove(from: repository, deletingBranch: false) }
  }
}

actor Gate {
  private var waiters: [CheckedContinuation<Void, Never>] = []
  private var isOpen = false

  func wait() async {
    if isOpen { return }
    await withCheckedContinuation { waiters.append($0) }
  }

  func open() {
    isOpen = true
    waiters.forEach { $0.resume() }
    waiters.removeAll()
  }
}

extension SessionTests {
  @Test func needsInputStateAndPendingPrompts() async throws {
    let gate = Gate()
    let session = try makeSession { _ in
      await gate.wait()
      return .allow()
    }
    var events = session.events.makeAsyncIterator()
    try await session.start()
    try await session.send("permission")

    let state = await waitFor(&events) { event -> SessionState? in
      guard case .stateChanged(let state) = event, state != .running else { return nil }
      return state
    }
    try await Task.sleep(for: .milliseconds(100))

    #expect(state == .requiresAction)
    #expect(await session.state == .requiresAction)
    #expect(await session.pendingPermissions.map(\.toolName) == ["Bash"])
    await gate.open()
    _ = await waitFor(&events, toolResultReply)
    #expect(await session.pendingPermissions.isEmpty)
    await session.close()
  }

  @Test func rewindFilesReportsChanges() async throws {
    let session = try makeSession()
    try await session.start()
    let preview = try await session.rewindFiles(to: "m1", dryRun: true)

    #expect(preview == RewindResult(canRewind: true, error: nil, filesChanged: ["/tmp/a.txt"], insertions: 2, deletions: 1))
    #expect(try await session.rewindFiles(to: "m1").canRewind)
    await session.close()
  }
}
