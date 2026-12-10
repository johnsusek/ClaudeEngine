<h1 align="center">ClaudeEngine</h1>

<p align="center"><img src="icon.svg" width="120" alt="ClaudeEngine icon"></p>

A Swift SDK for [Claude Code](https://code.claude.com). It runs the `claude` CLI as one long-lived process per conversation and speaks the same stream-json and control protocol as Anthropic's Agent SDK, which ships for Python and TypeScript only. A Mac app can drive Claude Code with it directly, with no Node or Python sidecar. It has no UI; [Theseus](https://github.com/johnsusek/Theseus) is one app built on it.

ClaudeEngine is an independent project, not made or endorsed by Anthropic.

## Features

- `ClaudeSession` runs one `claude` process per conversation. It sends prompts, changes the model, effort and permission mode mid-session, and passes permission requests, plan approvals and questions to a handler you supply.
- `HostServer` runs MCP tools inside your app, so the model can call into it without a separate server process.
- `Message` decodes every stream-json frame and transcript line into typed content blocks, keeping the raw JSON for anything newer than the library.

## Python SDK parity

Compared with Anthropic's Python `claude-agent-sdk` as of December 2026:

| Python SDK | ClaudeEngine |
|---|---|
| `ClaudeSDKClient` | `ClaudeSession` |
| `query()` one-shot call | Not yet; start a `ClaudeSession` and send one prompt |
| `include_partial_messages` | `includePartialMessages`, on by default |
| `can_use_tool` | Permission handler passed to `ClaudeSession` |
| `create_sdk_mcp_server` | `HostServer` and `HostTool` |
| `hooks` callbacks | Not yet; `hooks()` lists the hooks configured in settings |
| `interrupt`, `set_model`, `set_permission_mode` | `interrupt`, `setModel`, `setPermissionMode`, plus `setEffort`, `setFastMode`, `setOutputStyle` |
| `rewind_files`, `enable_file_checkpointing` | `rewindFiles(to:)`, `enableFileCheckpointing` |
| `get_mcp_status` and MCP runtime control | `mcpStatus`, `setMcpServers`, `setMcpServerEnabled`, `reconnectMcpServer` |
| `resume`, `fork_session` | `resume`, `resumeSessionAt`, `forkSession` |
| `system_prompt`, `allowed_tools`, `disallowed_tools`, `add_dirs`, `strict_mcp_config` | Same names on `SessionOptions` |
| `agents`, `setting_sources`, `plugins`, `output_format`, `max_turns`, `max_budget_usd`, `fallback_model`, `sandbox` | The matching CLI flags through `extraArguments`, or `settings` for sandbox |
| `session_store` | Not supported |
| Bundled CLI | Not supported; uses your installed `claude` |

ClaudeEngine also exposes control requests the Python SDK leaves out, such as `contextUsage`, `usage`, `generateTitle`, `stopTask` and `reloadPlugins`. [ARCHITECTURE.md](ARCHITECTURE.md) lists every public type and how it maps onto the CLI's protocol.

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

## Tests

```bash
swift test
```

The default suite needs no network. Live tests run real turns with your login and use a small amount of quota:

```bash
CLAUDE_ENGINE_LIVE=1 swift test --filter LiveTests
```

## License

MIT. See [LICENSE](LICENSE).
