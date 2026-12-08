#!/usr/bin/env -S python3 -I
# Stands in for one-shot `claude` subcommands.
import json, os, sys

args = sys.argv[1:]

if args[:1] == ["-p"]:
  prompt = sys.stdin.read()
  if prompt == "refuse":
    print(json.dumps({"type": "result", "subtype": "error_max_structured_output_retries", "is_error": True}))
  else:
    print(json.dumps({"type": "result", "subtype": "success", "is_error": False, "structured_output": {"argv": args, "prompt": prompt, "cwd": os.getcwd()}}))
elif args[:2] == ["plugin", "list"]:
  print(json.dumps({"installed": [{"id": "demo@market", "version": "1.0.0", "scope": "user", "enabled": True, "installPath": "/tmp/demo", "lastUpdated": "2026-01-01T00:00:00Z", "projectEnabled": False}], "available": [{"pluginId": "other@market", "name": "other", "description": "Other plugin", "marketplaceName": "market", "source": {"source": "github"}}] if "--available" in args else []}))
elif args[:3] == ["plugin", "marketplace", "list"]:
  print(json.dumps([{"name": "market", "source": "github", "repo": "owner/market", "installLocation": "/tmp/market"}]))
elif args[:2] == ["agents", "--json"]:
  print(json.dumps([{"pid": 12, "id": "a333eb89", "cwd": "/tmp", "kind": "background", "startedAt": 1795198201292, "sessionId": "a333eb89-5887-42e4-8fb2-9580d35ea638", "name": "ok reply", "status": "idle", "state": "done"}, {"cwd": "/tmp", "kind": "interactive", "pid": 40, "startedAt": 1782579751351, "sessionId": "f3b8fcd1-fb6e", "status": "busy"}]))
elif "untrusted" in args:
  print("Workspace not trusted. Run `claude` once and accept the trust prompt, then retry.")
  sys.exit(1)
elif args[:1] == ["--bg"]:
  print("Starting background service…\nbackgrounded · a333eb89\n  claude agents             list sessions")
elif "broken" in args:
  sys.stderr.write("Plugin broken not found\n")
  sys.exit(1)
else:
  print(json.dumps({"argv": args, "cwd": os.getcwd(), "path": os.environ.get("PATH")}))
