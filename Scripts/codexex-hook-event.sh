#!/usr/bin/env bash
set -euo pipefail
umask 077

event_name="${1:-unknown}"
# Hook logs are local diagnostics: CODEXEX_HOOK_LOG_DIR wins, then the routed
# XDG_STATE_HOME; with neither set, use the temporary directory, never a path under ~.
output_dir="${CODEXEX_HOOK_LOG_DIR:-${XDG_STATE_HOME:-${TMPDIR:-/tmp}}/codexex/hooks}"
mkdir -p "$output_dir"
# Only the daily files that this script writes: the folder can be one that the person chose.
find "$output_dir" -maxdepth 1 -type f -name '20[0-9][0-9]-[0-9][0-9]-[0-9][0-9].jsonl' -mtime +14 -delete

# Codex runs hooks in the folder of the open project. Isolated mode (-I) keeps Python from
# importing modules out of that folder. The program is passed with -c, so the payload stays on
# standard input and never reaches the environment or the argument list.
read -r -d '' program <<'PY' || true
import json
import os
import sys
from datetime import datetime, timezone

event_name = sys.argv[1]
output_dir = sys.argv[2]
raw = sys.stdin.buffer.read().decode("utf-8", "replace")

try:
    payload = json.loads(raw) if raw.strip() else {}
except Exception:
    payload = None
if not isinstance(payload, dict):
    payload = {"parse_error": True}

safe = {
    "captured_at": datetime.now(timezone.utc).isoformat(),
    "event": event_name,
    "cwd": payload.get("cwd") or payload.get("project_dir") or payload.get("workspace"),
    "tool": payload.get("tool_name") or payload.get("tool"),
    "session_id": payload.get("session_id") or payload.get("sessionId"),
    "turn_id": payload.get("turn_id") or payload.get("turnId"),
    "status": payload.get("status"),
}

path = os.path.join(output_dir, f"{datetime.now(timezone.utc).date().isoformat()}.jsonl")
with open(path, "a", encoding="utf-8") as handle:
    handle.write(json.dumps(safe, separators=(",", ":")) + "\n")
PY

python3 -I -c "$program" "$event_name" "$output_dir"
