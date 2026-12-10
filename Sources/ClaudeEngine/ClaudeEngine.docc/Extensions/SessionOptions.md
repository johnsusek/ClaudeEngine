# ``ClaudeEngine/SessionOptions``

## Overview

| Property | CLI flag |
|---|---|
| ``workingDirectory`` | process cwd |
| ``installation`` | binary and PATH; defaults to ``ClaudeInstallation/locate(shell:)`` |
| ``model``, ``effort``, ``permissionMode`` | `--model`, `--effort`, `--permission-mode` |
| ``thinkingDisplay`` | `--thinking-display` |
| ``resume``, ``resumeSessionAt``, ``forkSession``, ``sessionId`` | `--resume`, `--resume-session-at`, `--fork-session`, `--session-id` |
| ``worktree`` | `--worktree` |
| ``systemPrompt``, ``appendSystemPrompt`` | `--system-prompt`, `--append-system-prompt` |
| ``allowedTools``, ``disallowedTools`` | `--allowedTools`, `--disallowedTools` |
| ``additionalDirectories`` | `--add-dir` |
| ``mcpConfigs``, ``strictMcpConfig`` | `--mcp-config`, `--strict-mcp-config` |
| ``settings`` | `--settings` |
| ``includePartialMessages`` | `--include-partial-messages`, on by default |
| ``replayUserMessages`` | `--replay-user-messages` |
| ``enableFileCheckpointing``, ``enableTaskTools`` | `CLAUDE_CODE_ENABLE_SDK_FILE_CHECKPOINTING`, `CLAUDE_CODE_ENABLE_TODO_TOOLS` |
| ``promptSuggestions``, ``agentProgressSummaries`` | `initialize` request fields |
| ``environment`` | extra environment variables |
| ``extraArguments`` | any other flag |
