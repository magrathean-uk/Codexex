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

# A total that Codex leaves out is the input and the output together, so the summary is the same with and without it.
mkdir "$tmp_dir/derived-sessions"
python3 - "$repo_root/Scripts/codexex-status.sh" "$tmp_dir/derived-sessions" <<'PY'
import json
import os
import subprocess
import sys
from pathlib import Path

script, sessions = sys.argv[1], Path(sys.argv[2])


def counts(given, output, leave_out_total):
    usage = {"input_tokens": given, "cached_input_tokens": given // 2, "output_tokens": output}
    return usage if leave_out_total else {**usage, "total_tokens": given + output}


def row(minute, last, cumulative, percent):
    info = {"last_token_usage": last, "total_token_usage": cumulative, "model_context_window": 1000}
    payload = {"type": "token_count", "info": info, "rate_limits": {"primary": {"used_percent": percent}}}
    return json.dumps({"timestamp": f"2020-05-06T09:{minute:02}:00.000Z", "type": "event_msg", "payload": payload})


def header(**payload):
    return json.dumps({"type": "session_meta", "payload": {"cwd": "/tmp/App", "model": "demo", **payload}})


def summary(**files):
    for path in sessions.iterdir():
        path.unlink()
    for changed_at, (name, lines) in enumerate(files.items(), start=1):
        path = sessions / f"{name}.jsonl"
        path.write_text("\n".join(lines))
        os.utime(path, (changed_at, changed_at))
    status = json.loads(subprocess.run(
        [script], check=True, stdout=subprocess.PIPE, env={**os.environ, "CODEXEX_SESSIONS_DIR": str(sessions)}
    ).stdout)
    return status, {session["id"]: session["totalTokens"] for session in status["sessionAutopsies"]}


def family(last_missing, cumulative_missing, copies_missing):
    def tokens(minute, last, cumulative, percent, copied=False):
        return row(
            minute,
            counts(*last, copies_missing if copied else last_missing),
            counts(*cumulative, copies_missing if copied else cumulative_missing),
            percent,
        )

    def compaction(minute, context, cumulative, percent):
        # Its total is all it has, so it is written in every variant.
        last = {"input_tokens": 0, "cached_input_tokens": 0, "output_tokens": 0, "total_tokens": context}
        return row(minute, last, counts(*cumulative, cumulative_missing), percent)

    def first_two(minute):
        return [
            tokens(minute, (90, 10), (90, 10), 1, minute > 1), tokens(minute, (45, 5), (135, 15), 2, minute > 1),
        ]

    return summary(
        parent=[header(id="parent"), *first_two(1), tokens(2, (45, 5), (135, 15), 3), compaction(3, 500, (135, 15), 4)],
        child=[
            header(id="child", forked_from_id="parent"), header(id="parent"),
            *first_two(10), tokens(4, (27, 3), (162, 18), 5),
        ],
        grandchild=[
            header(id="grandchild", forked_from_id="child"), header(id="child", forked_from_id="parent"),
            tokens(20, (27, 3), (162, 18), 5, True), tokens(5, (18, 2), (180, 20), 6), tokens(6, (18, 2), (180, 20), 7),
        ],
        # The file of this parent is gone, so all rows count for the fork.
        orphan=[header(id="orphan", forked_from_id="gone"), *first_two(0)],
    )


expected, totals = family(False, False, False)
assert totals == {"parent": 150, "child": 30, "grandchild": 20, "orphan": 150}, expected
assert expected["resetWindows"]["primary"]["usedPercent"] == 7, expected
assert expected["contextWindowPercent"] == 2, expected
for variant in ((True, False, False), (False, True, False), (False, False, True), (True, True, False), (True, True, True)):
    assert family(*variant)[0] == expected, variant

older = row(1, counts(300, 100, False), counts(300, 100, False), 1)
for last, total, context in (
    (counts(500, 100, True), 1000, 60),
    ({"input_tokens": 600}, 1000, 60),
    ({"output_tokens": 600, "total_tokens": None}, 1000, 60),
    ({"total_tokens": 600}, 1000, 60),
    ({"input_tokens": 0, "output_tokens": 0, "total_tokens": 600}, 400, 60),
    # A reported zero stays zero, and a row without any count says nothing about the usage.
    ({"input_tokens": 500, "output_tokens": 100, "total_tokens": 0}, 400, 40),
    ({"input_tokens": 0, "output_tokens": 0}, 400, 40),
    ({}, 400, 40),
):
    status, _ = summary(single=[header(id="single"), older, row(2, last, None, 2)])
    assert (status["totalTokens"], status["contextWindowPercent"]) == (total, context), (last, status)
    assert status["resetWindows"]["primary"]["usedPercent"] == (1 if context == 40 else 2), (last, status)

# Cumulative counts that are all missing are unknown, so two such rows are not taken for a repeat.
status, _ = summary(single=[header(id="single"), row(1, counts(90, 10, True), {}, 1), row(2, counts(90, 10, True), {}, 2)])
assert status["totalTokens"] == 200, status

# A count that is not a whole number leaves the missing total unknown, and the other rows stay.
for bad in ("1,500", "", [1], [], {"a": 1}, 1.5, True, float("nan")):
    for name in ("input_tokens", "cached_input_tokens", "output_tokens"):
        broken = {**counts(90, 10, True), name: bad}
        status, _ = summary(single=[header(id="single"), older, row(2, broken, None, 2)])
        assert (status["totalTokens"], status["contextWindowPercent"]) == (400, 40), (broken, status)
        status, _ = summary(single=[header(id="single"), older, row(2, counts(90, 10, False), broken, 2)])
        assert (status["totalTokens"], status["contextWindowPercent"]) == (500, 10), (broken, status)
for parent in ([1], {"a": 1}):
    status, totals = summary(single=[header(id="single"), older], other=[header(id="other", forked_from_id=parent), older])
    assert totals == {"single": 400, "other": 400}, status
    status, _ = summary(single=[header(id="single"), older], empty=[header(id="empty", forked_from_id=parent)])
    assert status["totalTokens"] == 400, status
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
