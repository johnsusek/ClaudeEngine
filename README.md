<h1 align="center">ClaudeEngine</h1>

<p align="center"><img src="icon.svg" width="120" alt="ClaudeEngine icon"></p>

A Swift SDK for [Claude Code](https://code.claude.com). It runs the `claude` CLI as an Actor and speaks the same stream-json and control protocol as Anthropic's Agent SDK. A Mac app can drive Claude Code with it directly, with **no Node or Python** helpers. See [Theseus](https://github.com/johnsusek/Theseus) for a macOS app built on this.

### 📒 [Documentation](https://johnsusek.github.io/ClaudeEngine/documentation/claudeengine/) 

## Features

- `ClaudeSession` runs one `claude` process per conversation. It sends prompts, changes the model, effort and permission mode mid-session, and passes permission requests, plan approvals and questions to a handler you supply.
- `HostServer` runs MCP tools inside your app, so the model can call into it without a separate server process.
- `Message` decodes every stream-json frame and transcript line into typed content blocks, keeping the raw JSON for anything newer than the library.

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

## Documentation

The [documentation](https://johnsusek.github.io/ClaudeEngine/documentation/claudeengine/) covers permissions, host tools, reading transcripts, parity with the Python SDK and every type. To preview it locally:

```bash
swift package --disable-sandbox preview-documentation --target ClaudeEngine
```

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
