# Handling Permissions

Answer the CLI's permission prompts, plan approvals and questions from your own UI.

## Overview

Pass a ``PermissionHandler`` to ``ClaudeSession/init(options:permissionHandler:elicitationHandler:hostServers:)``. The CLI calls it for each tool call its rules and ``PermissionMode`` do not settle, and waits until it returns a ``PermissionDecision``.

Without a handler the CLI never asks, so tools outside your allow rules are denied. Allow tools up front with ``SessionOptions/allowedTools``.

@Snippet(path: "PermissionHandler")

### Tools that need their own UI

Some tools put a question to the user instead of asking for permission. ``PermissionRequest/requiresUserInteraction`` is set for them, and ``PermissionRequest`` reads their input for you:

| Tool | Read with | Answer with |
|---|---|---|
| ExitPlanMode | ``PermissionRequest/plan`` | ``PermissionDecision/approvePlan(continuingIn:)`` or ``PermissionDecision/rejectPlan(feedback:)`` |
| AskUserQuestion | ``PermissionRequest/questions`` | ``PermissionDecision/answer(_:to:)`` |
| Write, Edit | ``PermissionRequest/fileChange()`` | ``PermissionDecision/allow(updatedInput:updatedPermissions:)`` or ``PermissionDecision/deny(message:interrupt:)`` |
| Workflow | ``PermissionRequest/workflow`` | ``PermissionDecision/allow(updatedInput:updatedPermissions:)`` or ``PermissionDecision/deny(message:interrupt:)`` |

### Remember a choice

``PermissionRequest/suggestions`` holds rule changes the CLI offers, such as allowing a command for the rest of the session. Return one in the `updatedPermissions` of ``PermissionDecision/allow(updatedInput:updatedPermissions:)`` to apply it.

### Withdrawn requests

The CLI can withdraw a request, for example when the turn is interrupted. The session cancels the handler's task and sends ``SessionEvent/requestWithdrawn(requestId:)``, so close any prompt showing that ``PermissionRequest/requestId``. ``ClaudeSession/pendingPermissions`` lists the prompts still waiting.

### Elicitation

MCP servers can ask the user for input too, either a form described by a JSON schema or a URL to open. Pass an ``ElicitationHandler`` to answer them; without one, every elicitation is declined.
