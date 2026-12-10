# ``ClaudeEngine/Message/Kind``

## Overview

| Case | Frame |
|---|---|
| ``systemInit(_:)`` | `system/init` |
| ``status(_:)`` | `system/status` |
| ``taskSummary(_:)`` | `system/task_summary` |
| ``titleChanged(_:)`` | `system/session_title_changed` |
| ``promptSuggestion(_:)`` | `prompt_suggestion` |
| ``system(subtype:)`` | any other `system` frame |
| ``assistant(_:)`` | `assistant` |
| ``user(_:)`` | `user` |
| ``result(_:)`` | `result` |
| ``streamEvent(_:)`` | `stream_event` |
| ``unknown(type:)`` | anything else |
