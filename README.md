<h1 align="center">ClaudeEngine</h1>

<p align="center"><img src="icon.svg" width="120" alt="ClaudeEngine icon"></p>

An unofficial Swift port of the [Claude Agent SDK](https://code.claude.com/docs/en/agent-sdk/overview). It runs the `claude` CLI as an Actor and speaks the same stream-json and control protocol as Anthropic's TypeScript and Python SDKs, so a Mac app can drive Claude Code with **no Node or Python** helpers. Most of the Python SDK works, permission callbacks and in-process MCP tools included. Hook callbacks and the one-shot `query()` call don't exist yet; the [parity table](https://johnsusek.github.io/ClaudeEngine/documentation/claudeengine/pythonsdkparity) has the rest. For a full Mac app that uses it, see [Theseus](https://github.com/johnsusek/Theseus).

### 📒 [Documentation](https://johnsusek.github.io/ClaudeEngine/documentation/claudeengine/) 👈🏻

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

## License

MIT. See [LICENSE](LICENSE).
