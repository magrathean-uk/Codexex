#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
codex_home="${CODEX_HOME:-$HOME/.codex}"
mkdir -p "$codex_home"
# Hooks run in the folder of the open project, so a relative path would point into it.
codex_home="$(cd "$codex_home" && pwd)"
hooks_path="$codex_home/hooks.json"
config_path="$codex_home/config.toml"
# The hooks run outside the sandbox at every event, so they use a copy that a branch
# checked out later cannot change.
hook_script="$codex_home/codexex-hook-event.sh"

if [[ -f "$hooks_path" ]]; then
  cp "$hooks_path" "$hooks_path.codexex-backup-$(date +%Y%m%d%H%M%S)"
fi

python3 -I - "$hooks_path" "$hook_script" <<'PY'
import json
import os
import shlex
import shutil
import sys
import tempfile
from pathlib import Path

hooks_path = Path(sys.argv[1])
command = shlex.quote(sys.argv[2])

if hooks_path.exists():
    try:
        data = json.loads(hooks_path.read_text(encoding="utf-8"))
    except ValueError as error:
        sys.exit(f"{hooks_path} is not valid JSON and was left unchanged: {error}")
else:
    data = {}

hooks = data.setdefault("hooks", {})

def entry(event):
    return [{
        "matcher": "*",
        "hooks": [{
            "type": "command",
            "command": f"{command} {event.lower()}"
        }]
    }]

for event in ["SessionStart", "PermissionRequest", "PostToolUse", "Stop"]:
    hooks[event] = entry(event)

# A write can fail halfway, for example on a full disk, so the active file is replaced only
# after a complete write. A linked file is replaced at its target, so the link stays.
active_path = hooks_path.resolve()
descriptor, replacement = tempfile.mkstemp(dir=active_path.parent, prefix=f"{active_path.name}.codexex-new-")
try:
    with open(descriptor, "w", encoding="utf-8") as handle:
        handle.write(json.dumps(data, indent=2, sort_keys=True) + "\n")
    if active_path.exists():
        shutil.copymode(active_path, replacement)
    os.replace(replacement, active_path)
except BaseException:
    os.unlink(replacement)
    raise
PY

install -m 755 "$repo_root/Scripts/codexex-hook-event.sh" "$hook_script"

echo "Codexex companions installed in $hooks_path. The hook script is a copy, so run this again after an update."

if [[ ! -f "$config_path" ]]; then
  echo "There is no $config_path. The hooks run only when it contains:"
  printf '\n[features]\ncodex_hooks = true\n'
elif grep -Eq '^[[:space:]]*(\[[[:space:]]*"?features"?[[:space:]]*[].]|"?features"?[[:space:]]*[.=])' "$config_path"; then
  # An appended key would belong to the last table, and a second features table is invalid.
  echo "$config_path already sets features and was left unchanged. The hooks run only when its features include:"
  printf '\ncodex_hooks = true\n'
else
  config_backup="$config_path.codexex-backup-$(date +%Y%m%d%H%M%S)"
  cp "$config_path" "$config_backup"
  printf '\n[features]\ncodex_hooks = true\n' >> "$config_path"
  echo "Enabled codex_hooks in $config_path. The previous version is $config_backup"
fi
