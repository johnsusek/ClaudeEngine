import Foundation
import Testing
@testable import ClaudeEngine

struct DecodingTests {
  @Test func parsingKeepsBooleansApartFromNumbers() throws {
    let value = try JSONValue(parsing: Data(#"{"yes":true,"no":false,"one":1,"zero":0,"half":0.5,"none":null,"list":["x",2]}"#.utf8))

    #expect(value == ["yes": true, "no": false, "one": 1, "zero": 0, "half": 0.5, "none": nil, "list": ["x", 2]])
    #expect(try JSONValue(parsing: Data("\"bare\"".utf8)) == "bare")
  }

  @Test func decodesRecordedTurn() throws {
    let url = try #require(Bundle.module.url(forResource: "turn", withExtension: "jsonl", subdirectory: "Fixtures"))
    let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
    var kinds: [String] = []
    var deltas = ""

    for line in lines {
      let message = try JSONDecoder().decode(Message.self, from: Data(line.utf8))

      switch message.kind {
      case .systemInit(let info):
        #expect(info.claudeCodeVersion == "2.1.327")
        #expect(info.permissionMode == .default)
        kinds.append("init")
      case .assistant(let assistant):
        kinds.append("assistant")
        #expect(!assistant.message.content.isEmpty)
      case .user(let user):
        kinds.append("user")
        guard case .toolResult(let toolUseId, _, let isError) = user.content.first else {
          Issue.record("expected a tool result")
          continue
        }
        #expect(toolUseId.hasPrefix("toolu_"))
        #expect(!isError)
      case .result(let result):
        kinds.append("result")
        #expect(result.subtype == "success")
        #expect(result.stopReason == "end_turn")
      case .streamEvent(let stream):
        if case .contentBlockDelta(_, .text(let text)) = stream.event { deltas += text }
      case .taskSummary(let detail):
        kinds.append("summary:\(detail ?? "none")")
      case .status(let status):
        kinds.append("status:\(status.status ?? "none")")
        #expect(status.permissionMode == nil)
      case .titleChanged(let title):
        kinds.append("title:\(title)")
      case .promptSuggestion(let text):
        kinds.append("suggestion:\(text)")
      case .system(let subtype):
        kinds.append("system:\(subtype)")
      case .unknown(let type):
        kinds.append("unknown:\(type)")
      }
    }

    #expect(kinds.contains("init"))
    #expect(kinds.filter { $0 == "assistant" }.count == 2)
    #expect(kinds.contains("user"))
    #expect(kinds.contains("result"))
    #expect(kinds.contains("unknown:rate_limit_event"))
    #expect(kinds.filter { $0.hasPrefix("status:") } == ["status:requesting", "status:requesting"])
    #expect(kinds.filter { $0.hasPrefix("summary:") } == ["summary:Creating empty probe.txt in working directory", "summary:none"])
    #expect(deltas.contains("probe.txt"))
  }

  @Test func permissionUpdatesRoundTrip() throws {
    let raw: JSONValue = [
      ["type": "addRules", "rules": [["toolName": "Bash", "ruleContent": "ls"]], "behavior": "allow", "destination": "localSettings"],
      ["type": "setMode", "mode": "acceptEdits", "destination": "session"],
      ["type": "addDirectories", "directories": ["/tmp"], "destination": "session"],
      ["type": "futureUpdate", "destination": "session", "extra": 1],
      ["type": "addRules", "rules": [["toolName": "Bash"]], "behavior": "futureBehavior", "destination": "session"]
    ]
    let updates = try raw.decode([PermissionUpdate].self)

    #expect(updates[0] == .addRules([PermissionRule(toolName: "Bash", ruleContent: "ls")], behavior: .allow, destination: .localSettings))
    #expect(updates[1] == .setMode(.acceptEdits, destination: .session))
    #expect(updates[2] == .addDirectories(["/tmp"], destination: .session))
    #expect(updates[3] == .unknown(raw.array![3]))
    #expect(updates[4] == .unknown(raw.array![4]))
    #expect(try JSONValue(encodable: updates) == raw)
  }

  @Test func permissionRequestSurvivesOddSuggestions() throws {
    let unmodeled: JSONValue = ["type": "setMode", "mode": "plan", "destination": "futureDestination"]
    let request = try PermissionRequest(requestId: "perm-1", request: ["tool_name": "Bash", "permission_suggestions": [unmodeled, "not an object"]])

    #expect(request.suggestions == [.unknown(unmodeled), .unknown("not an object")])
    #expect(try PermissionRequest(requestId: "perm-2", request: ["tool_name": "Bash", "permission_suggestions": nil]).suggestions.isEmpty)
    #expect(try PermissionRequest(requestId: "perm-3", request: ["tool_name": "Bash", "permission_suggestions": "not a list"]).suggestions.isEmpty)
  }

  @Test func locateReadsPathBetweenShellNoise() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let shell = directory.appending(path: "noisy-shell")
    let script = "#!/bin/sh\necho 'Last login: today'\nfor last; do :; done\nPATH='\(directory.path):/usr/bin:/bin' /bin/sh -c \"$last\"\necho 'logout'\n"
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    for (file, contents) in [(shell, script), (directory.appending(path: "claude"), "#!/bin/sh\n")] {
      try Data(contents.utf8).write(to: file)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    }

    let installation = try await ClaudeInstallation.locate(shell: shell.path)

    #expect(installation.executable.path == directory.appending(path: "claude").path)
    #expect(installation.searchPath == "\(directory.path):/usr/bin:/bin")
  }

  @Test func lineSplitterKeepsUnicodeSeparators() {
    var splitter = LineSplitter()
    let first = splitter.feed(Array("{\"a\":\"x\u{2028}y\"}\n{\"b\"".utf8))
    let second = splitter.feed(Array(":1}\n\n".utf8))

    #expect(first.map { String(decoding: $0, as: UTF8.self) } == ["{\"a\":\"x\u{2028}y\"}"])
    #expect(second.map { String(decoding: $0, as: UTF8.self) } == ["{\"b\":1}"])
  }

  @Test func lineSplitterKeepsUnterminatedTail() {
    var splitter = LineSplitter()

    #expect(splitter.feed(Array("done\n".utf8)).count == 1)
    #expect(splitter.remainder == nil)
    #expect(splitter.feed(Array("tail".utf8)).isEmpty)
    #expect(splitter.remainder == Array("tail".utf8))
  }

  @Test func jsonValueDecodesEveryKind() throws {
    let value = try JSONDecoder().decode(JSONValue.self, from: Data(#"{"n":null,"b":true,"i":3,"s":"x","a":[1.5],"o":{"k":"v"}}"#.utf8))

    #expect(value["n"] == .null)
    #expect(value["b"]?.bool == true)
    #expect(value["i"]?.int == 3)
    #expect(value["a"]?.array?.first?.int == nil)
    #expect(JSONValue.number(1e300).int == nil)
    #expect(value["s"]?.string == "x")
    #expect(value["a"]?.array == [1.5])
    #expect(value["o"]?["k"]?.string == "v")
    #expect(try String(decoding: JSONValue.object(["path": "/a/b"]).encoded(), as: UTF8.self) == #"{"path":"/a/b"}"#)
  }

  @Test func argumentsFollowOptions() {
    var options = SessionOptions(workingDirectory: URL(filePath: "/tmp"))
    options.model = "opus"
    options.thinkingDisplay = .summarized
    options.resume = "abc"
    options.forkSession = true
    options.allowedTools = ["Read", "Bash(ls:*)"]
    options.additionalDirectories = [URL(filePath: "/var/data")]
    options.mcpConfigs = ["a.json", "b.json"]
    options.extraArguments = ["--debug"]
    let withPrompts = options.arguments(permissionPrompts: true)

    #expect(Array(withPrompts.prefix(6)) == ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose"])
    #expect(withPrompts.contains("--include-partial-messages"))
    #expect(withPrompts.joined(separator: " ").contains("--permission-prompt-tool stdio"))
    #expect(withPrompts.joined(separator: " ").contains("--model opus --thinking-display summarized --resume abc"))
    #expect(withPrompts.joined(separator: " ").contains("--allowedTools Read,Bash(ls:*)"))
    #expect(withPrompts.joined(separator: " ").contains("--fork-session --add-dir /var/data --mcp-config a.json --mcp-config b.json"))
    #expect(withPrompts.last == "--debug")
    #expect(!options.arguments(permissionPrompts: false).contains("--permission-prompt-tool"))
  }

  @Test func confinedSessionFlags() {
    var options = SessionOptions(workingDirectory: URL(filePath: "/tmp/scratch"))
    let plain = options.arguments(permissionPrompts: false)

    #expect(!plain.contains("--tools") && !plain.contains("--setting-sources") && !plain.contains("--no-session-persistence") && !plain.contains("--restricted"))

    options.tools = []
    options.settingSources = []
    options.noSessionPersistence = true
    let none = options.arguments(permissionPrompts: false)

    #expect(none.joined(separator: " ").contains("--tools  --setting-sources "))
    #expect(none.contains("--no-session-persistence"))

    options.tools = ["Read", "Write", "Edit"]
    options.restricted = true
    let edit = options.arguments(permissionPrompts: false)

    #expect(edit.joined(separator: " ").contains("--tools Read,Write,Edit"))
    #expect(edit.contains("--restricted"))
  }

  func decode(_ frame: JSONValue) throws -> Message { try frame.decode(Message.self) }

  @Test func keepsWholeFrameOnlyForSystemAndUnknown() throws {
    let reply: JSONValue = ["type": "assistant", "uuid": "u1", "timestamp": "2026-11-20T17:42:40.375Z", "parent_tool_use_id": "t9", "error": "rate_limit", "requestedModel": "opus", "effort": "high",
                            "message": ["id": "m1", "model": "claude-opus-5-5", "content": [["type": "text", "text": "Hi"]], "usage": ["input_tokens": 3, "speed": "fast"]]]
    let message = try decode(reply)
    guard case .assistant(let assistant) = message.kind else { Issue.record("not an assistant frame"); return }

    #expect(message.fields == nil)
    #expect(message.type == "assistant")
    #expect(message.uuid == "u1" && message.parentToolUseId == "t9" && message.error == "rate_limit")
    #expect(message.requestedModel == "opus" && message.effort == "high")
    #expect(message.timestamp == Message.date("2026-11-20T17:42:40.375Z"))
    #expect(assistant.message.usage?.speed == "fast")

    let retry: JSONValue = ["type": "system", "subtype": "api_retry", "attempt": 2, "error": ["message": "Connection error."]]
    #expect(try decode(retry).fields?["attempt"]?.int == 2)
    #expect(try decode(retry).error == "unknown")
    #expect(try decode(["type": "pr-link", "url": "https://example.com/pr/1"]).fields?["url"]?.string == "https://example.com/pr/1")
    #expect(try decode(["type": "user", "isReplay": true, "turnOrigin": "peer", "message": ["content": "Hi"]]).isReplay)
  }

  @Test func liveKindsAndMeta() throws {
    let frame: JSONValue = ["type": "user", "parent_tool_use_id": nil, "message": ["content": [["type": "tool_result", "tool_use_id": "t1", "content": "Opened.", "is_error": false]]],
                            "tool_result_meta": [["id": "t1", "permission_decision": ["decision": "accept"]], ["id": "t2", "non_execution_kind": "user-rejected"]],
                            "tool_use_result": ["content": [["type": "text", "text": "Opened."]], "_meta": ["theseus/address": "http://localhost:5173/"]]]
    guard case .user(let user) = try decode(frame).kind else { Issue.record("not a user frame"); return }

    #expect(user.nonExecution == ["t2": "user-rejected"])
    #expect(user.toolMeta?["theseus/address"]?.string == "http://localhost:5173/")
  }

  @Test func toolUseResultLeavesOutMediaBytes() throws {
    let frame: JSONValue = ["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "t1", "content": "ok"]]],
                            "toolUseResult": [["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": "AAAA"]], ["type": "text", "text": "shot"]]]
    let read: JSONValue = ["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "t2", "content": "ok"]]], "toolUseResult": ["type": "image", "file": ["base64": "AAAA", "type": "image/png"]]]
    guard case .user(let user) = try decode(frame).kind, case .user(let image) = try decode(read).kind else { Issue.record("not user frames"); return }

    #expect(user.toolUseResult == [["type": "image", "source": ["type": "base64", "media_type": "image/png"]], ["type": "text", "text": "shot"]])
    #expect(image.toolUseResult == ["type": "image", "file": ["type": "image/png"]])
  }

  @Test func savedKindsAndMeta() throws {
    let frame: JSONValue = ["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "t1", "content": "Opened."]]], "toolDenialKind": "interrupted", "mcpMeta": ["_meta": ["theseus/address": "http://localhost:5173/"]]]
    guard case .user(let user) = try decode(frame).kind else { Issue.record("not a user frame"); return }

    #expect(user.nonExecution == ["t1": "interrupted"])
    #expect(user.toolMeta?["theseus/address"]?.string == "http://localhost:5173/")
  }
}

struct SkillDecodingTests {
  @Test func decodesContextUsageSkills() throws {
    let json = #"{"categories":[],"totalTokens":1,"maxTokens":2,"percentage":0.5,"model":"m","skills":{"totalSkills":2,"includedSkills":2,"tokens":420,"skillFrontmatter":[{"name":"typesafe:typesafe-ai","source":"plugin","pluginName":"typesafe","pluginId":"typesafe@typesafe-ai","path":"/p/SKILL.md","tokens":228},{"name":"code-review","source":"built-in","tokens":402}]}}"#
    let usage = try JSONDecoder().decode(ContextUsage.self, from: Data(json.utf8))
    let skills = try #require(usage.skills)

    #expect(skills.totalSkills == 2)
    #expect(skills.skillFrontmatter[0].pluginName == "typesafe")
    #expect(skills.skillFrontmatter[1].path == nil)
    #expect(skills.skillFrontmatter[1].source == "built-in")
  }

  @Test func decodesBuiltinFlag() throws {
    let json = #"[{"name":"grill-me","description":"x (user)","argumentHint":""},{"name":"code-review","description":"y","argumentHint":"[low]","aliases":["review"],"builtin":true}]"#
    let commands = try JSONDecoder().decode([SlashCommand].self, from: Data(json.utf8))

    #expect(commands[0].builtin == nil)
    #expect(commands[1].builtin == true)
  }
}
