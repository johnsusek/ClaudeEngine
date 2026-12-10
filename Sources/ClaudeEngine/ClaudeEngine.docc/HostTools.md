# Host Tools

Give the model tools that run inside your app.

## Overview

A ``HostServer`` is an MCP server that lives in your process. The CLI reaches it over the session's control protocol, so there is no separate server to launch.

@Snippet(path: "HostTools")

The model sees each tool as `mcp__<server>__<tool>`, such as `mcp__app__show_file` above. A thrown error reaches the model as a failed call. ``HostToolCall/string(_:)`` throws ``EngineError/missingArgument(_:)`` for a missing argument, so the model learns what it left out.

### Permission

Host tools run without asking by default, because the session adds them to ``SessionOptions/allowedTools``. Set ``HostTool/asksPermission`` to send each call through your ``PermissionHandler`` instead. A ``HostTool/check`` closure can reject bad input before the handler sees the request, and the thrown error reaches the model as the denial.

``HostToolCall/wasAllowed`` tells the handler whether your permission handler approved this call, or whether the CLI ran it on its own through its permission mode or a rule.

### Results

A string literal makes a ``HostToolResult`` of text alone. To return a screenshot, add ``HostToolImage`` values. ``HostToolResult/meta`` carries data back to your app without the model seeing it. It arrives as ``UserMessage/toolMeta`` on the tool's result.
