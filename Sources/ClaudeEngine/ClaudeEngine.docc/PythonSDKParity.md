# Python SDK Parity

How ClaudeEngine maps to Anthropic's Python `claude-agent-sdk`.

## Overview

Compared with the Python SDK as of December 2026:

| Python SDK | ClaudeEngine |
|---|---|
| `ClaudeSDKClient` | ✅ ``ClaudeSession`` |
| `include_partial_messages` | ✅ ``SessionOptions/includePartialMessages``, on by default |
| `can_use_tool` | ✅ ``PermissionHandler`` |
| `create_sdk_mcp_server` | ✅ ``HostServer`` and ``HostTool`` |
| `interrupt`, `set_model`, `set_permission_mode` | ✅ ``ClaudeSession/interrupt(cancelQueued:)``, ``ClaudeSession/setModel(_:)``, ``ClaudeSession/setPermissionMode(_:)``, plus ``ClaudeSession/setEffort(_:)``, ``ClaudeSession/setFastMode(_:)``, ``ClaudeSession/setOutputStyle(_:)`` |
| `rewind_files`, `enable_file_checkpointing` | ✅ ``ClaudeSession/rewindFiles(to:dryRun:)``, ``SessionOptions/enableFileCheckpointing`` |
| `get_mcp_status` and MCP runtime control | ✅ ``ClaudeSession/mcpStatus()``, ``ClaudeSession/setMcpServers(_:)``, ``ClaudeSession/setMcpServerEnabled(_:enabled:)``, ``ClaudeSession/reconnectMcpServer(_:)`` |
| `resume`, `fork_session` | ✅ ``SessionOptions/resume``, ``SessionOptions/resumeSessionAt``, ``SessionOptions/forkSession`` |
| `system_prompt`, `allowed_tools`, `disallowed_tools`, `add_dirs`, `strict_mcp_config` | ✅ The same names on ``SessionOptions`` |
| `agents`, `setting_sources`, `plugins`, `output_format`, `max_turns`, `max_budget_usd`, `fallback_model`, `sandbox` | ✅ The matching CLI flags through ``SessionOptions/extraArguments``, or ``SessionOptions/settings`` for sandbox |
| `hooks` callbacks | ❌ Not yet; ``ClaudeSession/hooks()`` lists the hooks configured in settings |
| `query()` one-shot call | ❌ Not yet; start a ``ClaudeSession`` and send one prompt |
| `session_store` | ❌ Not supported |

ClaudeEngine also exposes control requests the Python SDK leaves out, such as ``ClaudeSession/contextUsage(summary:)``, ``ClaudeSession/usage()``, ``ClaudeSession/generateTitle(for:)``, ``ClaudeSession/stopTask(_:)`` and ``ClaudeSession/reloadPlugins()``. For any other subtype, ``ClaudeSession/request(_:_:timeout:)`` sends the raw request.
