# ClaudeEngine architecture

How the library is put together and what each public type does. The [README](README.md) covers installing and a first session.

## Protocol

ClaudeEngine launches `claude -p` with `--input-format stream-json --output-format stream-json` and keeps the process for the life of the session. The control protocol is undocumented and changes between CLI releases. Wire names here come from `@anthropic-ai/claude-agent-sdk` 0.3.329 and were checked against Claude Code 2.1.327; frames a newer CLI adds come through as `unknown`.

`start()` launches the process and runs the `initialize` handshake. The reply lists slash commands, models, agents, output styles and the account before any turn runs. One session owns one process. To continue after it exits, create a new session with `options.resume` set to the session id.

The CLI saves each session as `<session id>.jsonl` under `~/.claude/projects`, one frame per line. `Message.decode(_:from:)` reads those lines with the same types a live session emits.

## Sessions

`ClaudeSession` is an actor. It exposes one `AsyncStream<SessionEvent>`:

| Event | Meaning |
|---|---|
| `.message(Message)` | A stream-json frame: `systemInit`, `assistant`, `user`, `result`, `streamEvent`, another `system` subtype, or `unknown`. `message.raw` always holds the full JSON. |
| `.stateChanged(SessionState)` | `idle`, `running` or `requiresAction` |
| `.requestWithdrawn(requestId:)` | The CLI cancelled a permission or elicitation request. Your handler's task is cancelled. |
| `.unhandledControlRequest(JSONValue)` | A request the engine cannot serve |
| `.protocolError(String, frame:)` | A frame that failed to parse or decode |
| `.stderr(String)` | One line of CLI stderr |
| `.exited(ProcessExit)` | Always the last event |

Methods, all `async throws` unless noted:

- Messages: `send(_:)` (sync, returns the message uuid), `interrupt(cancelQueued:)`, `compact(instructions:)` (sync)
- Mid-session changes: `setModel`, `setPermissionMode`, `setMaxThinkingTokens`, `setEffort`, `setFastMode`, `setOutputStyle`, `applySettings`
- Reads: `contextUsage(summary:)`, `usage()` (session totals and plan limits), `settings()`, `appliedSettings()` (the model and effort the next request will use), `permissionRules()`, `hooks()`, `mcpStatus()`
- MCP and plugins: `setMcpServerEnabled`, `reconnectMcpServer`, `setMcpServers`, `reloadPlugins()`
- Files and tasks: `rewindFiles(to:dryRun:)`, `stopTask`, `taskOutput`, `updateSettings(_:in:)`
- Anything else: `request(subtype, fields)` sends a raw control request and returns the reply payload
- `close()` closes stdin and waits for the process to exit, terminating it after a timeout

## Permissions and questions

Pass a `PermissionHandler` to have the CLI ask before tools outside your allow rules run. Without a handler the CLI never asks, and those tools are denied.

```swift
let session = ClaudeSession(options: options) { request in
  if let plan = request.plan { return await askAboutPlan(plan.text) ? .approvePlan(continuingIn: .acceptEdits) : .rejectPlan(feedback: "Add tests first") }

  if let change = try? request.fileChange() { showDiff(change.original, change.proposed) }

  return .allow(updatedPermissions: request.suggestions)
}
```

`PermissionRequest` has the tool name, its input and the rules the CLI suggests saving. ExitPlanMode requests also fill `plan`, Workflow requests fill `workflow`, and for Write and Edit `fileChange()` reads the file from disk and returns the before and after text. `session.pendingPermissions` lists prompts that are still unanswered, for needs-input alerts.

An `ElicitationHandler` answers MCP servers that ask the user for input, either a form described by a JSON schema or a URL to open. With no handler set, the engine declines every elicitation.

## Host tools

A `HostServer` is an MCP server the host app runs in-process. Pass it in `ClaudeSession(hostServers:)`; the engine declares it in `initialize` and answers the CLI's `mcp_message` requests for it, and the model sees each `HostTool` as `mcp__<server>__<tool>`. Tools are marked always-loaded, and those without `asksPermission` join `--allowedTools`, so they run without a permission prompt. A tool that asks can have a `check`, which denies a request with bad input before the permission handler sees it. `HostToolCall.wasAllowed` tells a handler whether the permission handler allowed that very call, which is false when the CLI ran it without asking, through its mode, a rule or auto mode's classifier.

```swift
let server = HostServer(name: "app", tools: [
  HostTool(name: "show_file", description: "Shows a file to the user.", inputSchema: ["type": "object", "properties": ["path": ["type": "string"]]]) { call in
    try open(call.string("path"))
    return "Shown."
  },
  HostTool(name: "screenshot", description: "Returns a picture of the window.") { _ in
    HostToolResult("The window at 1x.", images: [HostToolImage(data: try capturePNG(), mimeType: "image/png")])
  }
])
```

A handler returns a `HostToolResult`: text, then any images. A string literal makes a text-only result, and a result with images and empty text sends only the images. A thrown error reaches the model as a failed call whose text is the error's `localizedDescription`.

In the transcript, the CLI turns each image into an `image` block with a base64 source, saves a copy under the session's `tool-results` folder and adds a text block `[Image: source: <path>]` after it, so `ContentBlock.toolResult` holds text, `.image(.base64(...))` and that path line. A failed call's content is written as a plain string with `is_error` set.

## Options

`SessionOptions` covers the CLI flags a host needs: model, effort, thinking display, permission mode, resume, `resumeSessionAt` (conversation rewind), fork, session id, system prompts, allowed and disallowed tools, added directories, MCP configs, settings, worktrees, partial messages, and user-message replay. `extraArguments` passes anything else.

`--resume` does not restore MCP configs, added directories, settings or tool lists, so set them on every launch.

`enableFileCheckpointing` backs up files before Edit and Write change them, which `rewindFiles` needs. Changes made through Bash are not tracked.

By default the engine finds `claude` on the login shell's PATH and passes that PATH to the process, because apps launched from Finder start with a minimal PATH. Set `options.installation` to use a specific binary.

`runCommand(_:_:in:environment:input:)` runs a short-lived command such as `git` or a `claude` subcommand and returns its stdout. A non-zero exit throws `EngineError.commandFailed` with the command's stderr.

## Not covered

Remote Control, `--cloud` and `--teleport` are interactive-only in Claude Code 2.1.327 and do not work over stream-json. Terminal-only commands such as `/login`, `/config` and `/permissions` do not run in `-p` mode, so the host app draws those screens from the reads above.

## Tests

The suite runs a fake CLI (`Tests/ClaudeEngineTests/Fixtures/fake_claude.py`) and replays recorded frames, so it needs no network.
