# Getting Started

Add the package, start a session and stream a reply.

## Overview

ClaudeEngine needs macOS 14 or later, Swift 6.2, and Claude Code installed and logged in, with `claude` on your login shell's PATH.

It is tested with Claude Code 2.1.327. The CLI's control protocol is undocumented and changes between releases, so pin an exact version of the package:

```swift
.package(url: "https://github.com/johnsusek/ClaudeEngine", exact: "0.10.0")
```

Then add `"ClaudeEngine"` to your target's dependencies.

### Start a session

``SessionOptions`` holds the CLI flags for one process. ``ClaudeSession`` launches it on ``ClaudeSession/start()``, and ``ClaudeSession/events`` yields everything it sends back. Read the events from a task before you start, so nothing is missed:

@Snippet(path: "QuickStart")

``ClaudeSession/start()`` returns ``InitializeInfo``, with the slash commands, agents and models the CLI offers, before any turn runs.

### Read the events

Each ``SessionEvent/message(_:)`` carries a ``Message``, whose ``Message/kind`` tells you what arrived:

- ``Message/Kind/streamEvent(_:)`` streams text and thinking as the model writes them, with ``SessionOptions/includePartialMessages`` on (the default).
- ``Message/Kind/assistant(_:)`` is the complete assistant message, including its tool calls.
- ``Message/Kind/user(_:)`` carries tool results.
- ``Message/Kind/result(_:)`` ends a turn, with its duration and usage.

``SessionEvent/stateChanged(_:)`` reports when the CLI goes idle, starts running or waits on your handlers. ``SessionEvent/exited(_:)`` is always last.

### Send more prompts

``ClaudeSession/send(_:uuid:initiator:)-(String,_,_)`` queues a prompt. A prompt sent mid-turn runs after the current turn. To attach an image or PDF, send ``InputBlock`` values, reading files with ``InputBlock/file(_:)``.

Between prompts, change the session with ``ClaudeSession/setModel(_:)``, ``ClaudeSession/setEffort(_:)`` and ``ClaudeSession/setPermissionMode(_:)``. Stop a turn with ``ClaudeSession/interrupt(cancelQueued:)``.

### End the session

``ClaudeSession/close(timeout:)`` closes stdin and waits for the process to exit. A session runs one process, so to continue the conversation later, create a new session with ``SessionOptions/resume`` set to the session id from ``SystemInit/sessionId``.
