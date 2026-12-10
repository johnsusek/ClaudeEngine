<h1 align="center">ClaudeEngine</h1>

<p align="center"><img src="icon.svg" width="120" alt="ClaudeEngine icon"></p>

A Swift SDK for [Claude Code](https://code.claude.com). It runs the `claude` CLI as one long-lived process per conversation and speaks the same stream-json and control protocol as Anthropic's Agent SDK. A Mac app can drive Claude Code with it directly, with no Node or Python sidecar. [Theseus](https://github.com/johnsusek/Theseus) is a macOS app built on it.

## Features

- `ClaudeSession` runs one `claude` process per conversation. It sends prompts, changes the model, effort and permission mode mid-session, and passes permission requests, plan approvals and questions to a handler you supply.
- `HostServer` runs MCP tools inside your app, so the model can call into it without a separate server process.
- `Message` decodes every stream-json frame and transcript line into typed content blocks, keeping the raw JSON for anything newer than the library.

## Python SDK parity

Compared with Anthropic's Python `claude-agent-sdk` as of December 2026:

| Python SDK | ClaudeEngine |
|---|---|
| `ClaudeSDKClient` | ✅ `ClaudeSession` |
| `query()` one-shot call | ❌ Not yet; start a `ClaudeSession` and send one prompt |
| `include_partial_messages` | ✅ `includePartialMessages`, on by default |
| `can_use_tool` | ✅ Permission handler passed to `ClaudeSession` |
| `create_sdk_mcp_server` | ✅ `HostServer` and `HostTool` |
| `hooks` callbacks | ❌ Not yet; `hooks()` lists the hooks configured in settings |
| `interrupt`, `set_model`, `set_permission_mode` | ✅ `interrupt`, `setModel`, `setPermissionMode`, plus `setEffort`, `setFastMode`, `setOutputStyle` |
| `rewind_files`, `enable_file_checkpointing` | ✅ `rewindFiles(to:)`, `enableFileCheckpointing` |
| `get_mcp_status` and MCP runtime control | ✅ `mcpStatus`, `setMcpServers`, `setMcpServerEnabled`, `reconnectMcpServer` |
| `resume`, `fork_session` | ✅ `resume`, `resumeSessionAt`, `forkSession` |
| `system_prompt`, `allowed_tools`, `disallowed_tools`, `add_dirs`, `strict_mcp_config` | ✅ Same names on `SessionOptions` |
| `agents`, `setting_sources`, `plugins`, `output_format`, `max_turns`, `max_budget_usd`, `fallback_model`, `sandbox` | ✅ The matching CLI flags through `extraArguments`, or `settings` for sandbox |
| `session_store` | ❌ Not supported |

ClaudeEngine also exposes control requests the Python SDK leaves out, such as `contextUsage`, `usage`, `generateTitle`, `stopTask` and `reloadPlugins`.

## Requirements

- macOS 14 or later, Swift 6.2
- Claude Code installed and logged in (`claude` on your login shell's PATH)

Tested with Claude Code 2.1.327. The CLI's control protocol is undocumented and changes between releases, so pin an exact version.

## Install

```swift
.package(url: "https://github.com/johnsusek/ClaudeEngine", exact: "0.10.0")
```

Then add `"ClaudeEngine"` to your target's dependencies.

## Quick start

```swift
import ClaudeEngine

var options = SessionOptions(workingDirectory: projectURL)
options.model = "opus"

let session = ClaudeSession(options: options) { request in
  // Show your own prompt here. The CLI waits until this returns.
  .allow()
}

Task {
  for await event in session.events {
    guard case .message(let message) = event else { continue }

    switch message.kind {
    case .streamEvent(let stream):
      if case .contentBlockDelta(_, .text(let text)) = stream.event { print(text, terminator: "") }
    case .result(let result):
      print("\nDone in \(result.durationMs) ms")
    default:
      break
    }
  }
}

let info = try await session.start()
print(info.commands.map(\.name))
try await session.send("Summarize the README in this folder.")
```

## API

Each `ClaudeSession` owns one `claude -p --input-format stream-json --output-format stream-json` process. Wire names come from `@anthropic-ai/claude-agent-sdk` 0.3.329; frames a newer CLI adds arrive as `unknown`.

### Types

| Type | Kind | Purpose |
|---|---|---|
| `ClaudeSession` | actor | One CLI process: send prompts, control requests, event stream |
| `SessionOptions` | struct | Launch flags for the process |
| `SessionEvent` | enum | Everything `session.events` yields |
| `SessionState` | enum | `idle`, `running`, `requiresAction` |
| `ProcessExit` | struct | Exit code, signal, failure and last stderr |
| `Message` | struct | One decoded stream-json frame or transcript line, plus its `raw` JSON |
| `ContentBlock` | enum | `text`, `thinking`, `redactedThinking`, `toolUse`, `toolResult`, `image`, `document`, `unknown` |
| `StreamEvent` | struct | Partial-message event: `messageStart`, `contentBlockStart`, `contentBlockDelta`, `contentBlockStop`, `messageDelta`, `messageStop` |
| `InputBlock` | enum | Prompt content: `text`, `image`, `document`; `InputBlock.file(_:)` reads one from disk |
| `JSONValue` | enum | Typed JSON with literal syntax and `string`, `int`, `bool`, `array`, `object` accessors |
| `PermissionHandler` | typealias | `(PermissionRequest) async -> PermissionDecision` |
| `PermissionRequest` | struct | Tool name, input, suggestions; `plan`, `workflow`, `questions`, `fileChange()` |
| `PermissionDecision` | enum | `allow`, `deny`, `approvePlan`, `rejectPlan`, `answer` |
| `PermissionMode` | struct | `default`, `acceptEdits`, `plan`, `auto`, `dontAsk`, `bypassPermissions` |
| `PermissionUpdate` | enum | Rule, mode and directory changes to save with an allow |
| `ElicitationHandler` | typealias | `(ElicitationRequest) async -> ElicitationResponse` |
| `ElicitationResponse` | enum | `accept(content:)`, `decline`, `cancel` |
| `HostServer` | struct | In-process MCP server: name, instructions, tools |
| `HostTool` | struct | Name, description, input schema, `asksPermission`, `check`, handler |
| `HostToolCall` | struct | `arguments`, `toolUseId`, `wasAllowed`, `string(_:)` |
| `HostToolResult` | struct | Text, images and `meta`; a string literal makes one |
| `InitializeInfo` | struct | `start()` reply: commands, agents, models, account, output styles |
| `ClaudeInstallation` | struct | The `claude` binary and PATH; `locate()` reads the login shell |
| `EngineError` | enum | Every error the library throws |
| `runCommand` | func | Runs a short-lived command and returns stdout |

### ClaudeSession

| Method | Returns | Purpose |
|---|---|---|
| `init(options:permissionHandler:elicitationHandler:hostServers:)` | | |
| `start()` | `InitializeInfo` | Launch and run the `initialize` handshake |
| `send(_:)` | `String` | Queue a prompt (text or `[InputBlock]`); returns its uuid |
| `interrupt(cancelQueued:)` | `InterruptReceipt` | Stop the turn |
| `compact(instructions:)` | `String` | Send `/compact` |
| `close(timeout:)` | | Close stdin, then terminate after the timeout |
| `setModel`, `setEffort`, `setPermissionMode`, `setMaxThinkingTokens`, `setFastMode`, `setOutputStyle` | | Mid-session changes |
| `applySettings(_:)` | | Session-only settings |
| `updateSettings(_:in:)` | | Write to a settings file |
| `setPromptSuggestionsPaused(_:)` | | |
| `settings()` | `JSONValue` | Merged settings |
| `appliedSettings()` | `AppliedSettings` | Model and effort the next request uses |
| `contextUsage(summary:)` | `ContextUsage` | Context window by category |
| `usage()` | `PlanUsage` | Session totals and plan limits |
| `permissionRules()` | `PermissionRules` | Rules and workspace directories |
| `hooks()` | `HooksListing` | Configured hooks and the event catalog |
| `mcpStatus()` | `[McpServerStatus]` | |
| `setMcpServers(_:)` | `McpSetServersResult` | Replace dynamic MCP servers |
| `setMcpServerEnabled(_:enabled:)`, `reconnectMcpServer(_:)` | | |
| `reloadPlugins()` | `PluginReload` | |
| `rewindFiles(to:dryRun:)` | `RewindResult` | Needs `enableFileCheckpointing` |
| `stopTask(_:)` | | Stop a background task |
| `taskOutput(_:)` | `TaskOutput` | |
| `generateTitle(for:)` | `String?` | |
| `rename(_:to:)` | | |
| `request(_:_:timeout:)` | `JSONValue` | Any other control request |
| `events` | `AsyncStream<SessionEvent>` | |
| `pendingPermissions` | `[PermissionRequest]` | Prompts still unanswered |

### SessionEvent

| Case | Meaning |
|---|---|
| `message(Message)` | A stream-json frame |
| `stateChanged(SessionState)` | Idle, running or waiting on a handler |
| `requestWithdrawn(requestId:)` | The CLI cancelled a request; its handler's task is cancelled |
| `unhandledControlRequest(JSONValue)` | A request the engine answered with an error |
| `protocolError(String, frame:)` | A frame that failed to parse |
| `stderr(String)` | One CLI stderr line |
| `exited(ProcessExit)` | Always last |

### Message.Kind

| Case | Frame |
|---|---|
| `systemInit(SystemInit)` | `system/init` |
| `status(SystemStatus)` | `system/status` |
| `taskSummary(String?)` | `system/task_summary` |
| `titleChanged(String)` | `system/session_title_changed` |
| `promptSuggestion(String)` | `prompt_suggestion` |
| `system(subtype:)` | Any other `system` frame |
| `assistant(AssistantMessage)` | `assistant` |
| `user(UserMessage)` | `user` |
| `result(ResultMessage)` | `result` |
| `streamEvent(StreamEvent)` | `stream_event` |
| `unknown(type:)` | Anything else |

`Message.decode(_:from:)` also reads the CLI's `~/.claude/projects/<project>/<session id>.jsonl` transcripts.

### SessionOptions

| Property | CLI flag |
|---|---|
| `workingDirectory` | process cwd |
| `installation` | binary and PATH; defaults to `ClaudeInstallation.locate()` |
| `model`, `effort`, `permissionMode` | `--model`, `--effort`, `--permission-mode` |
| `thinkingDisplay` | `--thinking-display` |
| `resume`, `resumeSessionAt`, `forkSession`, `sessionId` | `--resume`, `--resume-session-at`, `--fork-session`, `--session-id` |
| `worktree` | `--worktree` |
| `systemPrompt`, `appendSystemPrompt` | `--system-prompt`, `--append-system-prompt` |
| `allowedTools`, `disallowedTools` | `--allowedTools`, `--disallowedTools` |
| `additionalDirectories` | `--add-dir` |
| `mcpConfigs`, `strictMcpConfig` | `--mcp-config`, `--strict-mcp-config` |
| `settings` | `--settings` |
| `includePartialMessages` | `--include-partial-messages`, on by default |
| `replayUserMessages` | `--replay-user-messages` |
| `enableFileCheckpointing`, `enableTaskTools` | `CLAUDE_CODE_ENABLE_SDK_FILE_CHECKPOINTING`, `CLAUDE_CODE_ENABLE_TODO_TOOLS` |
| `promptSuggestions`, `agentProgressSummaries` | `initialize` request fields |
| `environment` | extra environment variables |
| `extraArguments` | any other flag |

### Host tools

```swift
let server = HostServer(name: "app", tools: [
  HostTool(name: "show_file", description: "Shows a file to the user.", inputSchema: ["type": "object", "properties": ["path": ["type": "string"]]]) { call in
    try open(call.string("path"))
    return "Shown."
  }
])
let session = ClaudeSession(options: options, hostServers: [server])
```

The model sees each tool as `mcp__<server>__<tool>`. Tools without `asksPermission` join `--allowedTools`. A thrown error reaches the model as a failed call.

### Behavior

- Without a permission handler the CLI never asks, so tools outside your allow rules are denied. Without an elicitation handler every elicitation is declined.
- `--resume` does not restore MCP configs, added directories, settings or tool lists; set them on every launch.
- File checkpointing does not track changes made through Bash.
- Remote Control, `--cloud`, `--teleport` and terminal-only commands such as `/login` and `/config` do not work over stream-json.

## Tests

The suite runs a fake CLI (`Tests/ClaudeEngineTests/Fixtures/fake_claude.py`) and replays recorded frames, so it needs no network.

```bash
swift test
```

Live tests run real turns with your login and use a small amount of quota:

```bash
CLAUDE_ENGINE_LIVE=1 swift test --filter LiveTests
```

## License

MIT. See [LICENSE](LICENSE).
