#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
codex_home="${CODEX_HOME:-$HOME/.codex}"
mkdir -p "$codex_home"
# Hooks run in the folder of the open project, so a relative path would point into it.
codex_home="$(cd "$codex_home" && pwd)"

python3 -I - "$repo_root/Scripts/codexex-hook-event.sh" "$codex_home" <<'PY'
import itertools
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
from datetime import datetime
from pathlib import Path

try:
    import tomllib
except ImportError:  # Python before 3.11, such as the one of the Xcode command line tools
    tomllib = None

source, codex_home = Path(sys.argv[1]), Path(sys.argv[2])
hooks_path = codex_home / "hooks.json"
config_path = codex_home / "config.toml"
# The hooks run outside the sandbox at every event, so they use a copy that a branch
# checked out later cannot change.
hook_script = codex_home / "codexex-hook-event.sh"
feature = "\n[features]\ncodex_hooks = true\n"
# An appended key would belong to the last table, and a second features table is invalid.
sets_features = re.compile(rb"""^[ \t]*(\[[ \t]*["']?features["']?[ \t]*[].]|["']?features["']?[ \t]*[.=])""", re.MULTILINE)


def new_hooks(original):
    try:
        data = {} if original is None else json.loads(original.decode("utf-8"))
    except ValueError as error:
        sys.exit(f"{hooks_path} is not valid JSON and was left unchanged: {error}")
    hooks = data.setdefault("hooks", {}) if isinstance(data, dict) else None
    if not isinstance(hooks, dict):
        sys.exit(f"{hooks_path} does not hold an object of hooks and was left unchanged.")
    for event in ["SessionStart", "PermissionRequest", "PostToolUse", "Stop"]:
        command = f"{shlex.quote(str(hook_script))} {event.lower()}"
        hooks[event] = [{"matcher": "*", "hooks": [{"type": "command", "command": command}]}]
    return (json.dumps(data, indent=2, sort_keys=True) + "\n").encode("utf-8")


def new_config(original):
    content = original + feature.encode("utf-8")
    if tomllib:
        for text in (original, content):
            try:
                tomllib.loads(text.decode("utf-8"))
            except ValueError as error:
                sys.exit(f"{config_path} cannot take the hooks setting and was left unchanged: {error}")
    return content


def write(path, content, mode):
    # The mode "x" never replaces a file that is already there.
    with open(path, "xb", opener=lambda name, flags: os.open(name, flags, 0o600)) as handle:
        try:
            handle.write(content)
            handle.flush()
            os.fsync(handle.fileno())
            os.chmod(path, mode)
        except BaseException:
            os.unlink(path)
            raise


class Change:
    """One file to switch, with its new and its previous version ready beside it."""

    def __init__(self, target, content, mode=None):
        self.target = target
        self.existed = os.path.lexists(target)
        self.folder = Path(tempfile.mkdtemp(dir=target.parent, prefix=f"{target.name}.codexex-new-"))
        changes.append(self)
        if mode is None:
            mode = target.stat().st_mode & 0o7777 if self.existed else 0o600
        write(self.folder / "new", content, mode)
        if self.existed:
            shutil.copy2(target, self.folder / "old", follow_symlinks=False)

    def switch(self):
        os.replace(self.folder / "new", self.target)
        switched.append(self)

    def undo(self):
        if self.existed:
            os.replace(self.folder / "old", self.target)
        else:
            os.unlink(self.target)


def back_up(path, content):
    stamp = datetime.now().strftime("%Y%m%d%H%M%S")
    for attempt in itertools.count():
        backup = Path(f"{path}.codexex-backup-{stamp}" + (f"-{attempt}" if attempt else ""))
        try:
            write(backup, content, path.stat().st_mode & 0o7777)
        except FileExistsError:
            continue
        # Only now is the file known to come from this run, and not from another one in the same second.
        backups.append(backup)
        return backup


changes, switched, backups = [], [], []
config_backup = None
try:
    script = source.read_bytes()
    hooks = hooks_path.read_bytes() if hooks_path.exists() else None
    config = config_path.read_bytes() if config_path.exists() else None
    enables_feature = config is not None and not sets_features.search(config)

    # Everything is written and checked before the first active file changes, because any of these
    # steps can fail, for example on a full disk. A linked file is replaced at its target, so the
    # link stays. The script is the exception: its link could lead into a checkout.
    # The script goes first and the setting that starts the hooks last.
    Change(hook_script, script, 0o755)
    if not script or subprocess.run(["bash", "-n", str(changes[0].folder / "new")]).returncode != 0:
        sys.exit(f"{source} is not a complete script. Nothing was changed.")
    Change(hooks_path.resolve(), new_hooks(hooks))
    if enables_feature:
        Change(config_path.resolve(), new_config(config))
    if hooks is not None:
        back_up(hooks_path, hooks)
    if enables_feature:
        config_backup = back_up(config_path, config)
    for change in changes:
        change.switch()
except BaseException as error:
    try:
        for change in reversed(switched):
            change.undo()
    except OSError as failure:
        # The previous versions are the only copies now, so they stay where they are.
        kept = ", ".join(str(old) for old in (change.folder / "old" for change in switched) if os.path.lexists(old))
        sys.exit(f"The install failed ({error}) and could not be undone ({failure}). Previous versions: {kept}")
    for backup in backups:
        os.unlink(backup)
    for change in changes:
        shutil.rmtree(change.folder, ignore_errors=True)
    if isinstance(error, OSError):
        sys.exit(f"The install failed and the previous files are still in place: {error}")
    raise
for change in changes:
    shutil.rmtree(change.folder, ignore_errors=True)

print(f"Codexex companions installed in {hooks_path}. The hook script is a copy, so run this again after an update.")
if config is None:
    print(f"There is no {config_path}. The hooks run only when it contains:\n{feature}", end="")
elif enables_feature:
    print(f"Enabled codex_hooks in {config_path}. The previous version is {config_backup}")
else:
    print(f"{config_path} already sets features and was left unchanged. The hooks run only when its features include:")
    print("\ncodex_hooks = true")
PY
