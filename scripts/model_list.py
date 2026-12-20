"""Read-only: ask a codex app-server (stdio) for model/list and print each model's hidden flag."""
import json
import subprocess
import sys

proc = subprocess.Popen([sys.argv[1], "app-server"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                        stderr=subprocess.DEVNULL, text=True, encoding="utf-8")


def send(msg):
    proc.stdin.write(json.dumps(msg) + "\n")
    proc.stdin.flush()


send({"jsonrpc": "2.0", "id": 1, "method": "initialize",
      "params": {"clientInfo": {"name": "picker-check", "title": "picker-check", "version": "0.0.1"}}})
send({"jsonrpc": "2.0", "method": "initialized"})
send({"jsonrpc": "2.0", "id": 2, "method": "model/list", "params": {}})
reply = {}
for line in proc.stdout:
    try:
        msg = json.loads(line)
    except ValueError:
        continue
    if msg.get("id") == 2:
        reply = msg
        break
proc.kill()
result = reply.get("result") or {}
items = result.get("data") or result.get("models") or []
print(f"{len(items)} models in model/list")
for item in items:
    print(f"  {item.get('id') or item.get('model') or item.get('slug')}: hidden={item.get('hidden')} "
          f"isDefault={item.get('isDefault')}")
if not items:
    print("raw reply:", json.dumps(reply)[:800])
