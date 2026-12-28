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

# Rows are compared by the moment they name, and a row from ahead of the clock is not recent.
TZ=Pacific/Kiritimati python3 - "$repo_root/Scripts/codexex-status.sh" "$tmp_dir/dated-sessions" <<'PY'
import json
import os
import subprocess
import sys
from datetime import datetime, timedelta, timezone
from pathlib import Path

script, sessions = sys.argv[1], Path(sys.argv[2])
sessions.mkdir()


def status_of(*rows, zone=None):
    lines = []
    for stamp, total in rows:
        usage = {"input_tokens": total, "output_tokens": 0, "total_tokens": total}
        info = {"last_token_usage": usage, "model_context_window": 100}
        limits = {"primary": {"used_percent": total}}
        payload = {"type": "token_count", "info": info, "rate_limits": limits}
        lines.append(json.dumps({"timestamp": stamp, "type": "event_msg", "payload": payload}))
    (sessions / "session.jsonl").write_text("\n".join(lines))
    status = json.loads(subprocess.run(
        [script], check=True, stdout=subprocess.PIPE,
        env={**os.environ, "CODEXEX_SESSIONS_DIR": str(sessions), "TZ": zone or os.environ["TZ"]}
    ).stdout)
    # No row leaves the figures that cover all time.
    assert status["totalTokens"] == sum(total for _, total in rows), status
    return status


def assert_latest(percent, *rows):
    for order in (rows, rows[::-1]):
        status = status_of(*order)
        stamp = next((stamp for stamp, total in rows if total == percent), None)
        assert (status["resetWindows"]["primary"] or {}).get("usedPercent") == percent, (order, status)
        assert status["contextWindowPercent"] == percent, (order, status)
        # The text of the row is shown as it is.
        assert status["limitsObservedAt"] == status["contextWindowObservedAt"] == stamp, (order, status)


assert_latest(2, ("2020-05-06T12:00:00+02:00", 1), ("2020-05-06T11:00:00Z", 2))
assert_latest(2, ("2020-05-06T23:30:00-03:00", 2), ("2020-05-07T01:00:00.5Z", 1))
assert_latest(2, ("2020-05-06T11:00:00Z", 1), ("2020-05-06T11:00:00.123456789Z", 2))
assert_latest(2, ("2020-05-06T11:00:00.25Z", 2), ("2020-05-06T11:00:00.100Z", 1))
assert_latest(2, ("not a time", 1), ("2020-05-06T11:00:00Z", 2))
assert_latest(2, ("2099-01-01T00:00:00Z", 1), ("2020-05-06T11:00:00Z", 2))
assert_latest(None, ("2099-01-01T00:00:00Z", 1))

# Of two rows of one moment, or without a time, the later one in the file counts.
for first, second in (("2020-05-06T13:00:00+02:00", "2020-05-06T11:00:00.000Z"), ("not a time", "")):
    status = status_of((first, 1), (second, 2))
    assert (status["resetWindows"]["primary"]["usedPercent"], status["contextWindowPercent"]) == (2, 2), status


def recent_tokens(moment, zone=None):
    status = status_of((moment.isoformat(), 30), zone=zone)
    return status["todayTokens"], status["weekTokens"]


midnight = datetime.now().replace(hour=0, minute=0, second=0, microsecond=0).astimezone(timezone.utc)
now = datetime.now(timezone.utc)
for moment, expected in (
    (midnight, (30, 30)),
    (midnight - timedelta(seconds=1), (0, 30)),
    (midnight - timedelta(days=6), (0, 30)),
    (midnight - timedelta(days=6, seconds=1), (0, 0)),
    (datetime(1, 1, 1, tzinfo=timezone.utc), (0, 0)),
    (now + timedelta(minutes=4), (30, 30)),
    (now + timedelta(minutes=10), (0, 0)),
    (now + timedelta(days=1), (0, 0)),
    (datetime(2099, 1, 1, tzinfo=timezone.utc), (0, 0)),
):
    assert recent_tokens(moment) == expected, (moment, expected, recent_tokens(moment))
# West of Greenwich the first moment of the calendar has no local date.
assert recent_tokens(datetime(1, 1, 1, tzinfo=timezone.utc), zone="America/New_York") == (0, 0)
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

for config in $'[features]\nother = true\n\n[mcp_servers.demo]\ncommand = "demo"' 'features.other = true'; do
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

echo "Codexex companion checks passed"
