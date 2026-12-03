<img src="icon.svg" width="120" alt="ClaudeEngine icon">

# ClaudeEngine

A Swift library that runs [Claude Code](https://code.claude.com) as one long-lived process and talks to it over stream-json and the control protocol. It has no UI. A host app builds its own screens on top of it; [Theseus](https://github.com/johnsusek/Theseus) is one. It is an independent project, not made or endorsed by Anthropic.

Anthropic's Agent SDK exists for TypeScript and Python only. ClaudeEngine speaks the same wire protocol from Swift, so a Mac app can drive the `claude` CLI directly without a Node sidecar.

## Features

- `ClaudeSession` runs one `claude` process per conversation. It sends prompts, changes the model, effort and permission mode mid-session, and passes permission requests, plan approvals and questions to a handler you supply.
- `Transcript`, `StreamingMessage` and `TaskList` turn the message stream into turns, tool calls, subagent threads and the task list, ready to draw. `Transcript(contentsOf:)` loads a past session from disk.
- `ClaudeWorkspace` is an `@Observable` app model that lists every session in `~/.claude/projects`, starts and resumes them, and stores titles, subsession links and archived flags the CLI doesn't keep.
- `ClaudeCLI` and `ClaudeWorktree` cover plugins, marketplaces, MCP config, background sessions and worktrees.

[ARCHITECTURE.md](ARCHITECTURE.md) describes the public types and how the library maps onto the CLI's protocol.

## Requirements

- macOS 14 or later, Swift 6.2
- Claude Code installed and logged in (`claude` on your login shell's PATH)

Version 0.4.0 was tested with Claude Code 2.1.327. The CLI's control protocol is undocumented and changes between releases, so pin an exact version.

## Install

```swift
.package(url: "https://github.com/johnsusek/ClaudeEngine", exact: "0.4.0")
```

Then add `"ClaudeEngine"` to your target's dependencies, and `"ClaudeWorkspace"` for the app model below.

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