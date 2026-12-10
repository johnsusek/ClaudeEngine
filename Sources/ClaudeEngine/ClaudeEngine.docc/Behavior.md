# Behavior

What the CLI does over stream-json that you might not expect.

## Overview

Each ``ClaudeSession`` owns one `claude -p --input-format stream-json --output-format stream-json` process. Wire names come from `@anthropic-ai/claude-agent-sdk` 0.3.329; frames a newer CLI adds arrive as ``Message/Kind/unknown(type:)``.

- Without a ``PermissionHandler`` the CLI never asks, so tools outside your allow rules are denied. Without an ``ElicitationHandler`` every elicitation is declined.
- `--resume` does not restore MCP configs, added directories, settings or tool lists; set them on every launch.
- ``SystemInit`` arrives with the first turn, not at launch. ``ClaudeSession/appliedSettings()`` reports the model and effort before then.
- File checkpointing does not track changes made through Bash.
- A stream-json session starts with fast mode off until ``ClaudeSession/setFastMode(_:)`` turns it on.
- Remote Control, `--cloud`, `--teleport` and terminal-only commands such as `/login` and `/config` do not work over stream-json.
