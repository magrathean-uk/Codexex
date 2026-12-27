#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
bash -n "$repo_root/Scripts/codexex-status.sh"
bash -n "$repo_root/Scripts/codexex-hook-event.sh"
bash -n "$repo_root/Scripts/install-codexex-companions.sh"

tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

sample='{"session_id":"s","turn_id":"t","cwd":"/tmp/Codexex","tool_name":"Bash","status":"completed"}'
# Hooks run in the open project, so a module there must not replace one of Python's own.
mkdir "$tmp_dir/project"
printf 'raise SystemExit("a module of the project was loaded")\n' >"$tmp_dir/project/json.py"
(
  cd "$tmp_dir/project"
  printf '%s\n' "$sample" | CODEXEX_HOOK_LOG_DIR="$tmp_dir" "$repo_root/Scripts/codexex-hook-event.sh" PostToolUse
  CODEXEX_SESSIONS_DIR="$tmp_dir/empty" "$repo_root/Scripts/codexex-status.sh" >/dev/null
)

python3 - "$tmp_dir" <<'PY'
import json
import pathlib
import sys

files = list(pathlib.Path(sys.argv[1]).glob("*.jsonl"))
assert len(files) == 1
event = json.loads(files[0].read_text(encoding="utf-8").strip())
assert event["event"] == "PostToolUse"
assert event["cwd"] == "/tmp/Codexex"
assert event["tool"] == "Bash"
PY

mkdir -p "$tmp_dir/sessions"
cat >"$tmp_dir/sessions/session-1.jsonl" <<'JSONL'
{"timestamp":"2026-05-06T09:00:00.000Z","type":"session_meta","payload":{"id":"session-1","cwd":"/tmp/Codexex"}}
{"timestamp":"2026-05-06T09:01:00.000Z","type":"turn_context","payload":{"turn_id":"turn-1","cwd":"/tmp/Codexex","model":"gpt-5.1-codex-max"}}
{"timestamp":"2026-05-06T09:01:01.000Z","type":"event_msg","payload":{"type":"exec_command_end","turn_id":"turn-1","cwd":"/tmp/Codexex"}}
{"timestamp":"2026-05-06T09:01:02.000Z","type":"event_msg","payload":{"type":"exec_command_end","turn_id":"turn-1","cwd":"/tmp/Codexex"}}
{"timestamp":"2026-05-06T09:01:03.000Z","type":"event_msg","payload":{"type":"exec_command_end","turn_id":"turn-1","cwd":"/tmp/Codexex"}}
{"timestamp":"2026-05-06T09:01:04.000Z","type":"event_msg","payload":{"type":"exec_command_end","turn_id":"turn-1","cwd":"/tmp/Codexex"}}
{"timestamp":"2026-05-06T09:01:05.000Z","type":"event_msg","payload":{"type":"exec_command_end","turn_id":"turn-1","cwd":"/tmp/Codexex"}}
{"timestamp":"2026-05-06T09:01:06.000Z","type":"event_msg","payload":{"type":"exec_command_end","turn_id":"turn-1","cwd":"/tmp/Codexex"}}
{"timestamp":"2026-05-06T09:01:07.000Z","type":"event_msg","payload":{"type":"exec_command_end","turn_id":"turn-1","cwd":"/tmp/Codexex"}}
{"timestamp":"2026-05-06T09:01:08.000Z","type":"event_msg","payload":{"type":"exec_command_end","turn_id":"turn-1","cwd":"/tmp/Codexex"}}
{"timestamp":"2026-05-06T09:01:09.000Z","type":"event_msg","payload":{"type":"exec_command_end","turn_id":"turn-1","cwd":"/tmp/Codexex"}}
{"timestamp":"2026-05-06T09:01:09.500Z","type":"event_msg","payload":{"type":"exec_command_end","turn_id":"turn-1","cwd":"/tmp/Codexex"}}
{"timestamp":"2026-05-06T09:01:10.000Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":2000000,"cached_input_tokens":1940000,"output_tokens":300,"reasoning_output_tokens":40,"total_tokens":2000300},"model_context_window":8000000}},"rate_limits":{"primary":{"used_percent":22.5,"window_minutes":300,"resets_at":1778079600},"secondary":{"used_percent":41.0,"window_minutes":10080,"resets_at":1778684400},"plan_type":"pro"}}
JSONL

status_json="$(CODEXEX_SESSIONS_DIR="$tmp_dir/sessions" "$repo_root/Scripts/codexex-status.sh")"
python3 - "$status_json" <<'PY'
import json
import sys

status = json.loads(sys.argv[1])
assert status["totalTokens"] == 2000300
assert status["allSessions"] == 1
assert status["sessionAutopsies"][0]["id"] == "session-1"
assert status["sessionAutopsies"][0]["project"] == "Codexex"
assert status["sessionAutopsies"][0]["commandCount"] == 10
assert status["attributionConfidence"]["level"] == "high"
assert status["cacheReadPressure"]["level"] == "high"
assert status["wasteSignals"][0]["kind"] == "highCacheRead"
assert status["wasteSignals"][1]["kind"] == "toolLoop"
assert status["wasteSignals"][2]["kind"] == "modelOverkill"
assert status["resetWindows"]["primary"]["usedPercent"] == 22.5
assert status["resetWindows"]["primary"]["resetsAt"] == "2026-05-06T15:00:00+00:00"
assert status["resetWindows"]["secondary"]["windowMinutes"] == 10080
assert status["planType"] == "pro"
assert status["contextWindowPercent"] == 25.0
PY

# Local midnight is on another UTC day in this zone, so a UTC count of today is always wrong here.
TZ=Pacific/Kiritimati python3 - "$repo_root/Scripts/codexex-status.sh" "$tmp_dir/more-sessions" <<'PY'
import json
import os
import subprocess
import sys
from datetime import datetime, timedelta, timezone
from pathlib import Path

script, sessions = sys.argv[1], Path(sys.argv[2])
sessions.mkdir()


# The fixed rows are from a past year, so they never fall on the day of the test.
def event(kind, stamp="2020-05-06T09:00:00.000Z", limits=None, **payload):
    return json.dumps({"timestamp": stamp, "type": kind, "payload": payload, "rate_limits": limits})


def tokens(stamp, given, output, total, percent=None):
    usage = {"input_tokens": given, "output_tokens": output, "total_tokens": total}
    info = {"last_token_usage": usage, "model_context_window": 1000 if percent else None}
    limits = {"primary": {"used_percent": percent}} if percent else None
    return event("event_msg", stamp, limits, type="token_count", info=info)


midnight = datetime.now().replace(hour=0, minute=0, second=0, microsecond=0).astimezone(timezone.utc)
older = sessions / "older.jsonl"
older.write_bytes("\n".join([
    "[]",
    '{"payload": [1]}',
    tokens("2020-05-06T08:00:00.000Z", 1, 0, 1, 90),
    tokens((midnight - timedelta(seconds=1)).isoformat(), 1, 0, 1),
    tokens(midnight.isoformat(), 2, 0, 2),
]).encode() + b"\n\xff\n")

command = event("event_msg", type="exec_command_end", turn_id="turn", cwd="/tmp/App/Helper")
(sessions / "fork.jsonl").write_text("\n".join([
    event("session_meta", id="fork", cwd="/tmp/App"),
    event("session_meta", id="parent", cwd="/tmp/Other"),
    event("turn_context", turn_id="turn", model="demo"),
    command,
    tokens("2020-05-06T09:01:00.000Z", 90, 10, 100, 20),
    command,
    tokens("2020-05-06T09:02:00.000Z", 90, 10, 100, 21),
    tokens("2020-05-06T09:03:00.000Z", 0, 0, 500, 22),
]))

# The older reading stays the older one, also in a file that was changed last.
for changed_at in (1, datetime.now().timestamp() + 60):
    os.utime(older, (changed_at, changed_at))
    status = json.loads(subprocess.run(
        [script], check=True, stdout=subprocess.PIPE, env={**os.environ, "CODEXEX_SESSIONS_DIR": str(sessions)}
    ).stdout)
    fork = status["sessionAutopsies"][0]
    assert (fork["id"], fork["project"], fork["commandCount"], fork["totalTokens"]) == ("fork", "App", 2, 200), fork
    assert status["totalTokens"] == 204, status
    assert status["todayTokens"] == 2, status
    assert status["resetWindows"]["primary"]["usedPercent"] == 22, status
    assert status["limitsObservedAt"] == "2020-05-06T09:03:00.000Z", status
    assert status["contextWindowPercent"] == 50, status
    assert status["contextWindowObservedAt"] == "2020-05-06T09:03:00.000Z", status
PY

# A row that Codex writes again, and the rows that a fork copies from its parent, count once.
mkdir "$tmp_dir/copied-sessions"
python3 - "$repo_root/Scripts/codexex-status.sh" "$tmp_dir/copied-sessions" <<'PY'
import json
import os
import subprocess
import sys
from pathlib import Path

script, sessions = sys.argv[1], Path(sys.argv[2])


def tokens(minute, last, cumulative, percent):
    usage = {"input_tokens": last, "cached_input_tokens": 0, "output_tokens": 0, "total_tokens": last}
    info = {"last_token_usage": usage, "total_token_usage": {"total_tokens": cumulative}}
    limits = {"primary": {"used_percent": percent}}
    payload = {"type": "token_count", "info": info, "rate_limits": limits}
    return json.dumps({"timestamp": f"2020-05-06T09:{minute:02}:00.000Z", "type": "event_msg", "payload": payload})


def header(**payload):
    return json.dumps({"type": "session_meta", "payload": payload})


(sessions / "parent.jsonl").write_text("\n".join([
    header(id="parent"), tokens(1, 100, 100, 1), tokens(2, 50, 150, 2), tokens(3, 50, 150, 5), tokens(4, 50, 200, 6),
]))
(sessions / "fork.jsonl").write_text("\n".join([
    header(id="fork", forked_from_id="parent"), header(id="parent"),
    tokens(10, 100, 100, 1), tokens(10, 50, 150, 2), tokens(10, 50, 150, 5), tokens(5, 30, 180, 7), tokens(6, 30, 180, 8),
]))
status = json.loads(subprocess.run(
    [script], check=True, stdout=subprocess.PIPE, env={**os.environ, "CODEXEX_SESSIONS_DIR": str(sessions)}
).stdout)
assert {row["id"]: row["totalTokens"] for row in status["sessionAutopsies"]} == {"parent": 200, "fork": 30}, status
# The repeated row carries the newer limits, and a copied row carries old ones with a new time.
assert status["resetWindows"]["primary"]["usedPercent"] == 8, status
PY

checkout="$tmp_dir/check out"
codex_home="$tmp_dir/codex home"
mkdir -p "$checkout" "$codex_home"
cp -R "$repo_root/Scripts" "$checkout/"
install_companions() {
  CODEX_HOME="$codex_home" "$checkout/Scripts/install-codexex-companions.sh"
}

# A relative folder must not end up in a command that runs in every project.
(cd "$tmp_dir" && CODEX_HOME=relative "$checkout/Scripts/install-codexex-companions.sh" >/dev/null)
grep -qF "$(cd "$tmp_dir/relative" && pwd)/codexex-hook-event.sh" "$tmp_dir/relative/hooks.json"

printf 'model = "demo"\n' >"$codex_home/config.toml"
install_companions >/dev/null
diff <(printf 'model = "demo"\n\n[features]\ncodex_hooks = true\n') "$codex_home/config.toml"
python3 - "$codex_home/hooks.json" <<'PY'
import json
import shlex
import sys
from pathlib import Path

hooks = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))["hooks"]
for entries in hooks.values():
    command = entries[0]["hooks"][0]["command"]
    assert Path(shlex.split(command)[0]) == Path(sys.argv[1]).with_name("codexex-hook-event.sh"), command
    assert Path(shlex.split(command)[0]).is_file(), command
PY

for config in $'[features]\nother = true\n\n[mcp_servers.demo]\ncommand = "demo"' 'features.other = true' $'[\'features\']\ncodex_hooks = true' "'features'.other = true"; do
  printf '%s\n' "$config" >"$codex_home/config.toml"
  install_companions >/dev/null
  diff <(printf '%s\n' "$config") "$codex_home/config.toml"
done

printf '{"hooks": {},}\n' >"$codex_home/hooks.json"
if install_companions >/dev/null 2>&1; then
  echo "The installer accepted a hooks.json that is not valid JSON" >&2
  exit 1
fi
diff <(printf '{"hooks": {},}\n') "$codex_home/hooks.json"

# A size limit stands in for a full disk: the compact file and its backup fit, the indented result does not.
linked_hooks="$tmp_dir/dotfiles/hooks.json"
mkdir "$tmp_dir/dotfiles"
python3 -c 'print("{\"demo\":[" + "0," * 12000 + "0]}")' >"$linked_hooks"
chmod 640 "$linked_hooks"
cp "$linked_hooks" "$tmp_dir/hooks-before.json"
ln -sf "$linked_hooks" "$codex_home/hooks.json"
if (ulimit -f 64 && install_companions) >/dev/null 2>&1; then
  echo "The installer reported success after an incomplete write" >&2
  exit 1
fi
cmp "$tmp_dir/hooks-before.json" "$linked_hooks"
test "$(ls "$tmp_dir/dotfiles")" = "hooks.json"

# With enough space again, a retry succeeds and keeps the link and the permissions.
install_companions >/dev/null
test -L "$codex_home/hooks.json"
grep -qF "codexex-hook-event.sh" "$linked_hooks"
test -n "$(find "$linked_hooks" -perm 640)"

# An install that fails at any step leaves every file as it was, and a retry keeps the earlier backups.
python3 - "$repo_root/Scripts" "$tmp_dir/recovery" <<'PY'
import json
import os
import shutil
import stat
import subprocess
import sys
from pathlib import Path

scripts, root = Path(sys.argv[1]), Path(sys.argv[2])
feature = "\n[features]\ncodex_hooks = true\n"
hooks_text = '{"hooks": {"Stop": [], "Other": [1]}, "mine": true}'
config_text = 'model = "demo"\n\n[mcp_servers.demo]\ncommand = "demo"'

# Stands in for python3. It lets the change of one active file fail, as on a disk with an error, or
# plays a second install that creates each backup file a moment earlier.
shim = root / "bin" / "python3"
shim.parent.mkdir(parents=True)
shim.write_text(f"""#!{sys.executable} -I
import os, sys
import pathlib  # Python 3.9 keeps its own reference to os.open, so load this before the change below.
replace = os.replace
def failing(source, target):
    if os.path.basename(target) == os.environ["FAIL_AT"] and os.path.basename(source) == "new":
        raise OSError("simulated failure")
    replace(source, target)
os.replace = failing
create, taken = os.open, set()
def rivalled(path, flags, *rest, **options):
    name = os.path.basename(path).split("-backup-")
    if "RIVAL" in os.environ and len(name) == 2 and name[0] not in taken:
        taken.add(name[0])
        with open(path, "x") as handle:
            handle.write("rival")
    return create(path, flags, *rest, **options)
os.open = rivalled
sys.argv = sys.argv[2:]
exec(compile(sys.stdin.read(), "installer", "exec"))
""")
shim.chmod(0o755)


def home(name, hooks=hooks_text, config=config_text):
    """A home whose settings are links into another folder, with modes of their own."""
    base = root / name
    (base / "dotfiles").mkdir(parents=True)
    (base / "home").mkdir()
    shutil.copytree(scripts, base / "Scripts")
    for file, content, mode in (("hooks.json", hooks, 0o640), ("config.toml", config, 0o604)):
        if content is not None:
            (base / "dotfiles" / file).write_text(content)
            (base / "dotfiles" / file).chmod(mode)
            (base / "home" / file).symlink_to(base / "dotfiles" / file)
    return base


def state(base):
    found = {}
    for path in sorted([*(base / "home").rglob("*"), *(base / "dotfiles").rglob("*")]):
        content = os.readlink(path) if path.is_symlink() else path.is_file() and path.read_bytes()
        found[str(path.relative_to(base))] = (content, stat.S_IMODE(path.lstat().st_mode))
    return found


def install(base, prefix="", **env):
    command = f'{prefix}exec "$0"'
    return subprocess.run(
        ["bash", "-c", command, str(base / "Scripts" / "install-codexex-companions.sh")],
        env={**os.environ, "CODEX_HOME": str(base / "home"), **env}, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    )


def refuses(base, *args, **env):
    before = state(base)
    result = install(base, *args, **env)
    assert result.returncode != 0, (base.name, result)
    assert state(base) == before, (base.name, result.stderr, sorted(state(base)))


# The command is missing or cut off, in a fresh home and in one with settings.
for name, settings in (("fresh", (None, None)), ("filled", (hooks_text, config_text))):
    base = home(f"missing-{name}", *settings)
    (base / "Scripts" / "codexex-hook-event.sh").unlink()
    refuses(base)
    for part in ("", "if true; then\n"):
        (base / "Scripts" / "codexex-hook-event.sh").write_text(part)
        refuses(base)

# Every active file can be the one that fails, before and after an earlier install.
for name in ("codexex-hook-event.sh", "hooks.json", "config.toml"):
    failing = {"PATH": f"{shim.parent}{os.pathsep}{os.environ['PATH']}", "FAIL_AT": name}
    base = home(f"switch-{name}")
    refuses(base, **failing)
    assert install(base).returncode == 0, name
    (base / "home" / "config.toml").write_text(config_text)
    (base / "Scripts" / "codexex-hook-event.sh").write_text("#!/usr/bin/env bash\ntrue\n")
    refuses(base, **failing)
# A hooks.json that the failed install created is gone again.
refuses(home("switch-new", None), **failing)

# The backup of this file fits below the size limit, and the file with the added setting does not.
refuses(home("short-config", config="#" * (64 * 1024 - 10) + "\n"), "ulimit -f 64; ")

for index, malformed in enumerate(("", "{", "[]", '{"hooks": []}', '{"hooks": null}')):
    refuses(home(f"hooks-{index}", malformed))
try:
    import tomllib
except ImportError:
    print("Skipped the check of a malformed config.toml: this Python has no TOML reader", file=sys.stderr)
else:
    refuses(home("config", config="model = \n"))

# Two attempts in the same second keep the original in a backup of its own.
base = home("repeated")
for _ in range(2):
    result = install(base)
    assert result.returncode == 0, result
    (base / "home" / "config.toml").write_text(config_text)
backups = {name: [path.read_text() for path in (base / "home").glob(f"{name}.codexex-backup-*")]
           for name in ("hooks.json", "config.toml")}
installed = (base / "home" / "hooks.json").read_text()
assert sorted(backups["hooks.json"]) == sorted([hooks_text, installed]), backups
assert backups["config.toml"] == [config_text] * 2, backups
assert install(base).returncode == 0
assert (base / "home" / "config.toml").read_text() == config_text + feature
for name, mode in (("hooks.json", 0o640), ("config.toml", 0o604)):
    assert (base / "home" / name).is_symlink(), name
    assert stat.S_IMODE((base / "dotfiles" / name).stat().st_mode) == mode, name
hooks = json.loads(installed)
assert hooks["mine"] is True and hooks["hooks"]["Other"] == [1] and hooks["hooks"]["Stop"], hooks
assert sorted(path.name for path in (base / "dotfiles").iterdir()) == ["config.toml", "hooks.json"]
command = base / "home" / "codexex-hook-event.sh"
assert command.read_bytes() == (scripts / "codexex-hook-event.sh").read_bytes()
assert stat.S_IMODE(command.stat().st_mode) == 0o755

# Another install can take the name of a backup just before this one does. It keeps that file.
base = home("parallel")
result = install(base, PATH=f"{shim.parent}{os.pathsep}{os.environ['PATH']}", FAIL_AT="", RIVAL="yes")
assert result.returncode == 0, result
for name, content in (("hooks.json", hooks_text), ("config.toml", config_text)):
    kept = sorted(path.read_text() for path in (base / "home").glob(f"{name}.codexex-backup-*"))
    assert kept == sorted([content, "rival"]), kept

# A command that is a link is replaced itself, so the file it led to stays as it was.
base = home("linked-command")
elsewhere = base / "dotfiles" / "command.sh"
elsewhere.write_text("mine")
(base / "home" / "codexex-hook-event.sh").symlink_to(elsewhere)
refuses(base, PATH=f"{shim.parent}{os.pathsep}{os.environ['PATH']}", FAIL_AT="config.toml")
assert install(base).returncode == 0
assert elsewhere.read_text() == "mine" and not (base / "home" / "codexex-hook-event.sh").is_symlink()
PY

echo "Codexex companion checks passed"
