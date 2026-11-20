#!/usr/bin/env -S python3 -I
# Stands in for one-shot `claude` subcommands.
import json, os, sys

args = sys.argv[1:]

if args[:2] == ["plugin", "list"]:
  print(json.dumps({"installed": [{"id": "demo@market", "version": "1.0.0", "scope": "user", "enabled": True, "installPath": "/tmp/demo", "lastUpdated": "2026-01-01T00:00:00Z", "projectEnabled": False}], "available": [{"pluginId": "other@market", "name": "other", "description": "Other plugin", "marketplaceName": "market", "source": {"source": "github"}}] if "--available" in args else []}))
elif args[:3] == ["plugin", "marketplace", "list"]:
  print(json.dumps([{"name": "market", "source": "github", "repo": "owner/market", "installLocation": "/tmp/market"}]))
elif "broken" in args:
  sys.stderr.write("Plugin broken not found\n")
  sys.exit(1)
else:
  print(json.dumps({"argv": args, "cwd": os.getcwd(), "path": os.environ.get("PATH")}))
