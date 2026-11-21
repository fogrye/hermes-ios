#!/usr/bin/env python3
"""A minimal MCP server over stdio for the isolated dashboard: one `echo` tool, no dependencies.

The audit stack lists it under `mcp_servers` with `enabled: false`, so a turn that asks Hermes to enable it opens the
connection card (`manage_connections` action `enable`). Pure standard library.
"""
import json
import sys


def reply(request_id, result):
    sys.stdout.write(json.dumps({"jsonrpc": "2.0", "id": request_id, "result": result}) + "\n")
    sys.stdout.flush()


for line in sys.stdin:
    try:
        message = json.loads(line)
    except ValueError:
        continue
    method, request_id = message.get("method"), message.get("id")
    if request_id is None:
        continue
    if method == "initialize":
        version = (message.get("params") or {}).get("protocolVersion", "2024-11-05")
        reply(request_id, {"protocolVersion": version, "capabilities": {"tools": {}},
                           "serverInfo": {"name": "audit-mcp", "version": "0.1.0"}})
    elif method == "tools/list":
        reply(request_id, {"tools": [{"name": "echo", "description": "Echoes its text back.",
                                      "inputSchema": {"type": "object", "properties": {"text": {"type": "string"}}}}]})
    elif method == "tools/call":
        text = ((message.get("params") or {}).get("arguments") or {}).get("text", "")
        reply(request_id, {"content": [{"type": "text", "text": text}]})
    else:
        reply(request_id, {})
