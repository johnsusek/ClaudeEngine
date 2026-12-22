# ``ClaudeEngine``

Drive Claude Code from Swift.

@Metadata {
  @PageImage(purpose: icon, source: "icon", alt: "ClaudeEngine icon")
}

## Overview

ClaudeEngine runs the `claude` CLI as one long-lived process per conversation and speaks the same stream-json and control protocol as Anthropic's Agent SDK. A Mac app can drive Claude Code with it directly, with no Node or Python sidecar.

- ``ClaudeSession`` runs one `claude` process per conversation. It sends prompts, changes the model, effort and permission mode mid-session, and passes permission requests, plan approvals and questions to a handler you supply.
- ``HostServer`` runs MCP tools inside your app, so the model can call into it without a separate server process.
- ``Message`` decodes every stream-json frame and transcript line into typed content blocks, keeping the JSON of `system` frames and of anything newer than the library.

## Topics

### Essentials

- <doc:GettingStarted>
- ``ClaudeSession``
- ``SessionOptions``
- ``SessionEvent``
- ``SessionState``
- ``TurnInitiator``
- ``ProcessExit``

### Permissions

- <doc:HandlingPermissions>
- ``PermissionHandler``
- ``PermissionRequest``
- ``PermissionDecision``
- ``PermissionMode``
- ``PermissionRule``
- ``PermissionUpdate``
- ``FileChange``
- ``PlanProposal``
- ``WorkflowProposal``
- ``UserQuestion``

### Elicitation

- ``ElicitationHandler``
- ``ElicitationRequest``
- ``ElicitationResponse``

### Host Tools

- <doc:HostTools>
- ``HostServer``
- ``HostTool``
- ``HostToolCall``
- ``HostToolResult``
- ``HostToolImage``

### Messages

- <doc:ReadingTranscripts>
- ``Message``
- ``SystemInit``
- ``SystemStatus``
- ``AssistantMessage``
- ``UserMessage``
- ``ResultMessage``
- ``Usage``
- ``StreamEvent``
- ``ContentBlock``
- ``InputBlock``
- ``MediaSource``
- ``JSONValue``

### Control Replies

- ``InitializeInfo``
- ``SlashCommand``
- ``AppliedSettings``
- ``SettingsFile``
- ``ContextUsage``
- ``PlanUsage``
- ``PermissionRules``
- ``McpServerStatus``
- ``McpSetServersResult``
- ``PluginReload``
- ``HooksListing``
- ``TaskOutput``
- ``RewindResult``
- ``InterruptReceipt``

### Installation and Errors

- ``ClaudeInstallation``
- ``EngineError``
- ``runCommand(_:_:in:environment:input:)``

### Reference

- <doc:PythonSDKParity>
- <doc:Behavior>
