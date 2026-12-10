# ``ClaudeEngine/ClaudeSession``

## Topics

### Starting and Ending

- ``init(options:permissionHandler:elicitationHandler:hostServers:)``
- ``start()``
- ``close(timeout:)``
- ``events``
- ``options``

### Sending

- ``send(_:uuid:initiator:)-(String,_,_)``
- ``send(_:uuid:initiator:)-([InputBlock],_,_)``
- ``interrupt(cancelQueued:)``
- ``compact(instructions:)``

### Changing the Session

- ``setModel(_:)``
- ``setEffort(_:)``
- ``setPermissionMode(_:)``
- ``setFastMode(_:)``
- ``setOutputStyle(_:)``
- ``setMaxThinkingTokens(_:)``
- ``setPromptSuggestionsPaused(_:)``
- ``applySettings(_:)``
- ``updateSettings(_:in:)``
- ``rename(_:to:)``
- ``generateTitle(for:)``

### Reading State

- ``state``
- ``exit``
- ``initializeInfo``
- ``systemInit``
- ``commands``
- ``pendingPermissions``
- ``settings()``
- ``appliedSettings()``
- ``contextUsage(summary:)``
- ``usage()``
- ``permissionRules()``
- ``hooks()``

### MCP Servers and Plugins

- ``mcpStatus()``
- ``setMcpServers(_:)``
- ``setMcpServerEnabled(_:enabled:)``
- ``reconnectMcpServer(_:)``
- ``reloadPlugins()``

### Files and Background Tasks

- ``rewindFiles(to:dryRun:)``
- ``stopTask(_:)``
- ``taskOutput(_:)``

### Other Control Requests

- ``request(_:_:timeout:)``
