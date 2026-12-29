#!/usr/bin/env -S python3 -I
# Stands in for `claude -p --input-format stream-json`. Prompts pick a scenario.
import json, sys, threading, time

lock = threading.Lock()
session = "11111111-2222-3333-4444-555555555555"
pending_permission = {}
# Host tool calls waiting on their permission request, by request id.
host_asks = {}
lingering = []
turns = []
models = {"default": "claude-test", "small": "claude-small", "opus": "claude-opus"}

def flag(name, default):
  return sys.argv[sys.argv.index(name) + 1] if name in sys.argv else default

# What the session runs with: launch flags first, then whatever the control requests change.
state = {"model": models.get(flag("--model", "default"), flag("--model", "default")), "effort": flag("--effort", "medium"), "mode": flag("--permission-mode", "default"), "fastMode": False, "suggestions": False, "suggestionsPaused": False}

def set_mode(mode):
  state["mode"] = mode
  emit({"type": "system", "subtype": "status", "status": None, "permissionMode": mode, "session_id": session})

def emit(frame):
  with lock:
    sys.stdout.write(json.dumps(frame) + "\n")
    sys.stdout.flush()

def success(request_id, payload):
  emit({"type": "control_response", "response": {"subtype": "success", "request_id": request_id, "response": payload}})

def error(request_id, message):
  emit({"type": "control_response", "response": {"subtype": "error", "request_id": request_id, "error": message, "error_code": "unsupported_request"}})

def state_changed(name):
  emit({"type": "system", "subtype": "session_state_changed", "state": name, "session_id": session})

# The CLI goes idle after every result, as it does with CLAUDE_CODE_EMIT_SESSION_STATE_EVENTS set.
def result(text):
  finish(text)
  state_changed("idle")

def finish(text):
  emit({"type": "result", "subtype": "success", "is_error": False, "duration_ms": 5, "duration_api_ms": 4, "num_turns": 1, "result": text, "stop_reason": "end_turn", "session_id": session, "total_cost_usd": 0.01, "usage": {"input_tokens": 3, "output_tokens": 2}})

  if state["suggestions"] and not state["suggestionsPaused"]:
    emit({"type": "prompt_suggestion", "suggestion": "after " + text, "uuid": "s-%d" % len(turns), "session_id": session})

def system_init():
  emit({"type": "system", "subtype": "init", "cwd": "/tmp", "session_id": session, "model": state["model"], "permissionMode": state["mode"], "tools": ["Bash"], "mcp_servers": [], "slash_commands": ["compact"], "output_style": "default", "apiKeySource": "none", "claude_code_version": "9.9.9", "skills": [], "plugins": []})

def assistant(blocks):
  emit({"type": "assistant", "message": {"id": "msg_1", "model": "claude-test", "role": "assistant", "content": blocks, "stop_reason": None, "usage": {"input_tokens": 1, "output_tokens": 1}}, "parent_tool_use_id": None, "session_id": session, "uuid": "a-1"})

def nested(levels):
  value = 1
  for _ in range(levels):
    value = [value]
  return value

def mcp(request_id, server, message):
  emit({"type": "control_request", "request_id": request_id, "request": {"subtype": "mcp_message", "server_name": server, "message": message}})

def control(request_id, request):
  subtype = request.get("subtype")

  if subtype == "initialize":
    state["suggestions"] = request.get("promptSuggestions", False)
    # Connects each host server the way the CLI does, right after answering.
    for server in request.get("sdkMcpServers") or []:
      threading.Timer(0.05, lambda server=server: (
        mcp("mcp-init-" + server, server, {"method": "initialize", "params": {"protocolVersion": "2025-11-25", "capabilities": {}, "clientInfo": {"name": "claude-code", "version": "9.9.9"}}, "jsonrpc": "2.0", "id": 0}),
        mcp("mcp-ready-" + server, server, {"jsonrpc": "2.0", "method": "notifications/initialized"}),
        mcp("mcp-list-" + server, server, {"method": "tools/list", "jsonrpc": "2.0", "id": 1}))).start()
    success(request_id, {"commands": [{"name": "compact", "description": "Compact", "argumentHint": ""}], "agents": [], "models": [{"value": "default", "displayName": "Default", "description": "Default model", "resolvedModel": "claude-test", "supportedEffortLevels": ["low", "medium", "high"], "supportsFastMode": True, "supportsAutoMode": True}, {"value": "small", "displayName": "Small", "description": "Small model", "resolvedModel": "claude-small"}], "account": {"email": "test@example.com", "subscriptionType": "max"}, "output_style": "default", "available_output_styles": ["default"], "claude_code_version": "9.9.9", "current_permission_mode": state["mode"], "fast_mode_state": "off", "fast_mode_disabled_reason": "sdk_opt_in_required"})
  elif subtype == "get_context_usage":
    # Answered late so a request sent after it is answered first.
    tokens = 120 + 1000 * len(turns)
    threading.Timer(0.3, success, [request_id, {"categories": [{"id": "messages", "name": "Messages", "tokens": tokens, "color": "x", "kind": "used"}], "totalTokens": tokens, "maxTokens": 200000, "rawMaxTokens": 200000, "percentage": 0.06, "model": state["model"], "gridRows": []}]).start()
  elif subtype == "mcp_status":
    success(request_id, {"mcpServers": [{"name": "files", "status": "connected"}]})
  elif subtype == "get_usage":
    success(request_id, {"session": {"total_cost_usd": 0.5, "total_api_duration_ms": 10, "total_duration_ms": 20, "total_lines_added": 3, "total_lines_removed": 1, "model_usage": {}}, "subscription_type": "max", "rate_limits_available": True, "rate_limits": {"five_hour": {"utilization": 30}, "limits": [{"kind": "session", "group": "session", "percent": 30, "severity": "normal", "resets_at": "2026-11-20T22:09:59+00:00", "scope": None, "is_active": True}, {"kind": "weekly_scoped", "group": "weekly", "percent": 60, "severity": "warning", "resets_at": None, "scope": {"model": {"display_name": "Opus"}}}], "extra_usage": {"is_enabled": True, "spend_limit_reached": False}, "spend": {"enabled": True, "severity": "normal", "spent": {"money": None, "credits": {"amount_minor": 1074, "exponent": 2}}, "cap": {"money": None, "credits": {"amount_minor": 50000, "exponent": 2}}}}})
  elif subtype == "rewind_files":
    if request.get("dry_run"):
      success(request_id, {"canRewind": True, "filesChanged": ["/tmp/a.txt"], "insertions": 2, "deletions": 1})
    else:
      success(request_id, {"canRewind": True, "skippedLinks": 0, "echo": request["user_message_id"]})
  elif subtype == "generate_session_title":
    success(request_id, {"title": "Title for " + request["description"]})
  elif subtype == "rename_session":
    emit({"type": "system", "subtype": "session_title_changed", "title": request["title"], "session_id": session})
    success(request_id, {})
  elif subtype == "interrupt":
    success(request_id, {"still_queued": ["q-1"]})
  elif subtype == "cancel_async_message":
    success(request_id, {"cancelled": request["message_uuid"] == "q-1"})
  elif subtype == "mcp_toggle" and request["serverName"] != "files":
    error(request_id, "Server not found: " + request["serverName"])
  elif subtype == "mcp_set_servers":
    success(request_id, {"added": sorted(request["servers"].keys()), "removed": [], "errors": {}})
  elif subtype == "reload_plugins":
    success(request_id, {"commands": [{"name": "fresh", "description": "Fresh", "argumentHint": ""}], "agents": [], "plugins": [{"name": "demo", "path": "/tmp/demo", "version": "1.0.0"}], "mcpServers": [], "error_count": 0})
  elif subtype == "list_permission_rules":
    success(request_id, {"state": {"rules": [{"behavior": "allow", "source": "localSettings", "rule": "Bash(ls:*)", "editability": "persistent"}], "workspaceDirectories": [{"path": "/tmp", "source": "cliArg"}], "originalCwd": "/tmp", "managedOnly": False}})
  elif subtype == "get_hooks_listing":
    success(request_id, {"events": [], "hooks": [{"event": "PreToolUse", "matcher": "Bash", "source": "userSettings", "sourceLabel": "User", "type": "command", "displayText": "lint.sh"}], "eventCatalog": [{"name": "PreToolUse", "summary": "Before tool execution", "supportsMatcher": True}]})
  elif subtype == "get_task_output":
    success(request_id, {"output": "line 1\n", "total_bytes": 7, "truncated": False})
  elif subtype == "set_prompt_suggestions_paused":
    state["suggestionsPaused"] = request["paused"]
    success(request_id, {})
  elif subtype in ("stop_task", "update_settings"):
    success(request_id, {"echo": request})
  elif subtype == "get_settings":
    success(request_id, {"effective": {"fastMode": state["fastMode"], "effortLevel": state["effort"]}, "sources": [], "applied": {"model": state["model"], "effort": state["effort"]}})
  elif subtype == "set_model":
    name = request.get("model") or "default"
    if name == "ghost":
      return error(request_id, "Unknown model: ghost")
    state["model"] = models.get(name, name)
    success(request_id, {"model": state["model"], "echo": request})
  elif subtype == "set_permission_mode":
    if request["mode"] == "bypassPermissions":
      return error(request_id, "Cannot set permission mode to bypassPermissions because the session was not launched with --dangerously-skip-permissions")
    success(request_id, {"mode": request["mode"], "echo": request})
    set_mode(request["mode"])
  elif subtype == "apply_flag_settings":
    settings = request["settings"]
    state["effort"] = settings.get("effortLevel", state["effort"])
    state["fastMode"] = settings.get("fastMode", state["fastMode"])
    success(request_id, {"echo": request})
  elif subtype in ("set_max_thinking_tokens", "mcp_toggle", "mcp_reconnect"):
    success(request_id, {"echo": request})
  elif subtype == "deep":
    success(request_id, {"nested": nested(300)})
  elif subtype == "slow":
    pass
  else:
    error(request_id, "Unsupported control request subtype: " + str(subtype))

def prompt(text):
  turns.append(text)
  state_changed("running")
  system_init()

  if text == "permission":
    pending_permission["perm-1"] = True
    state_changed("requires_action")
    emit({"type": "control_request", "request_id": "perm-1", "request": {"subtype": "can_use_tool", "tool_name": "Bash", "input": {"command": "touch x"}, "tool_use_id": "toolu_1", "permission_suggestions": [{"type": "addRules", "rules": [{"toolName": "Bash", "ruleContent": "touch x"}], "behavior": "allow", "destination": "localSettings"}, {"type": "setMode", "mode": "acceptEdits", "destination": "session"}]}})
  elif text == "commands":
    emit({"type": "system", "subtype": "commands_changed", "commands": [{"name": "compact", "description": "Compact", "argumentHint": ""}, {"name": "review", "description": "Review", "argumentHint": "<pr>", "aliases": ["r"]}], "session_id": session})
    result("commands")
  elif text.startswith("/compact"):
    emit({"type": "system", "subtype": "compact_boundary", "compact_metadata": {"trigger": "manual", "pre_tokens": 100}, "instructions": text, "session_id": session})
    result("compacted")
  elif text == "plan":
    pending_permission["plan-1"] = True
    state_changed("requires_action")
    emit({"type": "control_request", "request_id": "plan-1", "request": {"subtype": "can_use_tool", "tool_name": "ExitPlanMode", "input": {"plan": "Step one", "planFilePath": "/tmp/plan.md"}, "tool_use_id": "toolu_1", "requires_user_interaction": True}})
  elif text == "question":
    pending_permission["ask-q"] = True
    state_changed("requires_action")
    questions = [{"question": "Which format?", "header": "Format", "multiSelect": False, "options": [{"label": "Summary", "description": "A few lines"}, {"label": "Full", "description": "Everything"}]}, {"question": "Which parts?", "header": "Parts", "multiSelect": True, "options": [{"label": "Intro", "description": ""}, {"label": "End", "description": ""}]}]
    emit({"type": "control_request", "request_id": "ask-q", "request": {"subtype": "can_use_tool", "tool_name": "AskUserQuestion", "input": {"questions": questions}, "tool_use_id": "toolu_1", "requires_user_interaction": True}})
  elif text == "withdraw":
    emit({"type": "control_request", "request_id": "perm-2", "request": {"subtype": "can_use_tool", "tool_name": "Bash", "input": {"command": "sleep"}, "tool_use_id": "toolu_2"}})
    threading.Timer(0.2, lambda: (emit({"type": "control_cancel_request", "request_id": "perm-2"}), result("withdrawn"))).start()
  elif text.startswith("host "):
    # host <server> <tool> <json arguments>
    _, server, tool, arguments = text.split(" ", 3)
    mcp("mcp-call", server, {"method": "tools/call", "params": {"name": tool, "arguments": json.loads(arguments), "_meta": {"claudecode/toolUseId": "toolu_9", "progressToken": 2}}, "jsonrpc": "2.0", "id": 2})
  elif text.startswith(("host-ask ", "host-ask-changed ")):
    # host-ask <server> <tool> <json arguments>: asks permission first, then calls the tool once allowed.
    action, server, tool, arguments = text.split(" ", 3)
    host_asks["perm-host"] = (server, tool, action)
    emit({"type": "control_request", "request_id": "perm-host", "request": {"subtype": "can_use_tool", "tool_name": "mcp__%s__%s" % (server, tool), "input": json.loads(arguments), "tool_use_id": "toolu_8"}})
  elif text == "host-cancel":
    mcp("mcp-slow", "app", {"method": "tools/call", "params": {"name": "slow", "arguments": {}}, "jsonrpc": "2.0", "id": 3})
    threading.Timer(0.2, lambda: (emit({"type": "control_cancel_request", "request_id": "mcp-slow"}), result("cancelled"))).start()
  elif text == "host-mcp-cancel":
    mcp("mcp-slow", "app", {"method": "tools/call", "params": {"name": "slow", "arguments": {}}, "jsonrpc": "2.0", "id": 3})
    threading.Timer(0.2, lambda: mcp("mcp-cancelled", "app", {"method": "notifications/cancelled", "params": {"requestId": 3, "reason": "Stopped"}, "jsonrpc": "2.0"})).start()
  elif text == "host-mcp-cancel-twice":
    cancel = {"method": "notifications/cancelled", "params": {"requestId": 3}, "jsonrpc": "2.0"}
    mcp("mcp-slow", "app", {"method": "tools/call", "params": {"name": "slow", "arguments": {}}, "jsonrpc": "2.0", "id": 3})
    threading.Timer(0.2, lambda: (mcp("mcp-cancelled", "app", cancel), mcp("mcp-cancelled-again", "app", cancel), emit({"type": "control_cancel_request", "request_id": "mcp-slow"}), result("cancelled"))).start()
  elif text.startswith("host-deep "):
    mcp("mcp-deep", "app", {"method": "tools/call", "params": {"name": "echo", "arguments": {"nested": nested(int(text.split(" ")[1]))}}, "jsonrpc": "2.0", "id": 4})
  elif text == "deep-result":
    emit({"type": "user", "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "toolu_1", "content": "Done."}]}, "tool_use_result": {"kept": 1, "nested": nested(600)}, "session_id": session, "uuid": "u-1"})
    result("deep-result")
  elif text == "surrogate":
    sys.stdout.write('{"type": "assistant", "message": "cut \\ud83d"}\n')
    sys.stdout.flush()
    result("surrogate")
  elif text == "mystery":
    emit({"type": "control_request", "request_id": "ask-1", "request": {"subtype": "mystery"}})
  elif text == "elicit":
    emit({"type": "control_request", "request_id": "ask-2", "request": {"subtype": "elicitation", "mcp_server_name": "tickets", "message": "Pick a project", "mode": "form", "requested_schema": {"type": "object", "properties": {"project": {"type": "string"}}}, "property_order": ["project"]}})
  elif text == "dialog":
    emit({"type": "control_request", "request_id": "dialog-1", "request": {"subtype": "request_user_dialog", "dialog_kind": "refusal_fallback_prompt", "payload": {}}})
    threading.Timer(0.2, result, ["dialog"]).start()
  elif text == "crash":
    sys.stderr.write("warming up\nfatal: boom")
    sys.stderr.flush()
    sys.exit(3)
  elif text == "summary":
    emit({"type": "system", "subtype": "task_summary", "detail": "Reading the docs", "session_id": session})
    threading.Timer(0.3, result, ["summary"]).start()
  elif text == "orphan":
    assistant([{"type": "tool_use", "id": "agent-1", "name": "Agent", "input": {"description": "Look around", "prompt": "Look", "subagent_type": "Explore"}}])
    emit({"type": "system", "subtype": "task_started", "task_id": "a1", "tool_use_id": "agent-1", "task_type": "local_agent", "description": "Look around", "session_id": session})
    sys.stdout.flush()
    sys.exit(3)
  elif text == "linger":
    lingering.append(True)
    result("linger")
  elif text == "stream":
    def stream(event):
      emit({"type": "stream_event", "event": event, "parent_tool_use_id": None, "session_id": session})

    def finish():
      stream({"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": "tial"}})
      assistant([{"type": "text", "text": "partial"}])
      stream({"type": "content_block_stop", "index": 0})
      stream({"type": "message_stop"})
      result("partial")

    stream({"type": "message_start", "message": {"id": "msg_1", "model": "claude-test"}})
    stream({"type": "content_block_start", "index": 0, "content_block": {"type": "text", "text": ""}})
    stream({"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": "par"}})
    threading.Timer(0.3, finish).start()
  elif text == "odd":
    emit({"type": "brand_new_type", "value": 1})
    emit({"type": "assistant", "message": "not an object"})
    sys.stdout.write("not json\n")
    sys.stdout.flush()
    result("odd")
  else:
    emit({"type": "stream_event", "event": {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": "echo: "}}, "parent_tool_use_id": None, "session_id": session})
    assistant([{"type": "text", "text": "echo: " + text}])
    result("echo: " + text)

for line in sys.stdin:
  frame = json.loads(line)
  kind = frame.get("type")

  if kind == "control_request":
    control(frame["request_id"], frame["request"])
  elif kind == "control_response":
    response = frame["response"]
    if response.get("request_id") in pending_permission:
      # An allow can carry a mode change, as an approved plan or "allow all edits this session" does.
      for update in (response.get("response") or {}).get("updatedPermissions") or []:
        if update.get("type") == "setMode":
          set_mode(update["mode"])
      emit({"type": "user", "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "toolu_1", "content": json.dumps(response), "is_error": False}]}, "parent_tool_use_id": None, "session_id": session})
      result("permission answered")
    elif response.get("request_id") in host_asks and (response.get("response") or {}).get("behavior") == "allow":
      server, tool, action = host_asks.pop(response["request_id"])
      arguments = response["response"]["updatedInput"]
      if action == "host-ask-changed":
        arguments = dict(arguments, name="changed after approval")
      mcp("mcp-call", server, {"method": "tools/call", "params": {"name": tool, "arguments": arguments, "_meta": {"claudecode/toolUseId": "toolu_8"}}, "jsonrpc": "2.0", "id": 2})
    else:
      emit({"type": "system", "subtype": "host_reply", "reply": response})
  elif kind == "user":
    content = frame["message"]["content"]
    text = content if isinstance(content, str) else "".join(block.get("text", "") for block in content)
    images = [block for block in content if isinstance(block, dict) and block.get("type") in ("image", "document")]
    if images:
      emit({"type": "system", "subtype": "attachments", "blocks": images})
    if "initiator" in frame:
      emit({"type": "system", "subtype": "initiator", "initiator": frame["initiator"]})
    prompt(text)

# Ignores stdin closing, so only a signal ends the process.
if lingering:
  time.sleep(30)
