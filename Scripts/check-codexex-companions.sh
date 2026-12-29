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

# A payload that is not an object gets the same fallback as one that is not JSON.
mkdir "$tmp_dir/hook-fallback"
for payload in '[]' '[1]' 'null' '"text"' '3' 'not json' '' '{}' "$sample"; do
  printf '%s' "$payload" | CODEXEX_HOOK_LOG_DIR="$tmp_dir/hook-fallback" "$repo_root/Scripts/codexex-hook-event.sh" Stop
done
python3 - "$tmp_dir/hook-fallback" <<'PY'
import json
import pathlib
import sys

# The test can run across midnight, which starts a second file.
files = sorted(pathlib.Path(sys.argv[1]).glob("*.jsonl"))
events = [json.loads(line) for path in files for line in path.read_text(encoding="utf-8").splitlines()]
fields = ("event", "cwd", "tool", "session_id", "turn_id", "status")
assert all(set(event) == {"captured_at", *fields} for event in events), events
rows = [tuple(event[name] for name in fields) for event in events]
assert rows == [("Stop", None, None, None, None, None)] * 8 + [
    ("Stop", "/tmp/Codexex", "Bash", "s", "t", "completed")
], rows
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

# A row with a malformed part is left out and counted, and the rows around it stay.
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
# At the file limit, newer wins, then larger, then the later path.
python3 - "$repo_root/Scripts/codexex-status.sh" "$tmp_dir/ranked" <<'PY'
import json
import os
import subprocess
import sys
from pathlib import Path

script, sessions = sys.argv[1], Path(sys.argv[2])
sessions.mkdir()
for name, modified, padding, count in [("z", 1, 3, 1), ("y", 2, 1, 2), ("a", 2, 2, 3), ("b", 2, 2, 4)]:
    path = sessions / f"{name}.jsonl"
    usage = {"total_tokens": count}
    payload = {"type": "token_count", "info": {"last_token_usage": usage}}
    path.write_text(json.dumps({"payload": payload}) + " " * padding)
    os.utime(path, (modified, modified))

for limit, expected in [(1, 4), (2, 7), (3, 9), (4, 10)]:
    env = {**os.environ, "CODEXEX_SESSIONS_DIR": str(sessions), "CODEXEX_STATUS_MAX_FILES": str(limit)}
    status = json.loads(subprocess.check_output([script], env=env))
    assert status["totalTokens"] == expected, status
PY
python3 - "$repo_root/Scripts/codexex-status.sh" "$tmp_dir/malformed" <<'PY'
import json
import os
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

script, root = sys.argv[1], Path(sys.argv[2])


def row(kind, minute, limits=None, **payload):
    stamp = f"2020-05-06T09:{minute:02}:00.000Z"
    return {"timestamp": stamp, "type": kind, "payload": payload, "rate_limits": limits}


def tokens(minute, info, limits=None, **payload):
    return row("event_msg", minute, limits, type="token_count", info=info, **payload)


def usage(total, cumulative=None, **counts):
    info = {"last_token_usage": {"input_tokens": total, "output_tokens": 0, "total_tokens": total, **counts}}
    return {**info, "total_token_usage": {"total_tokens": cumulative}} if cumulative else info


def read(name, rows):
    folder = root / name
    folder.mkdir(parents=True)
    (folder / "file.jsonl").write_text("\n".join(json.dumps(item) for item in rows))
    result = subprocess.run([script], stdout=subprocess.PIPE, env={**os.environ, "CODEXEX_SESSIONS_DIR": str(folder)})
    assert result.returncode == 0, name
    return json.loads(result.stdout)


header = row("session_meta", 0, id="demo", cwd="/tmp/App", model="demo-model")
limits = {"primary": {"used_percent": 0, "window_minutes": 300, "resets_at": 1778079600}, "plan_type": "pro"}
before, after = tokens(1, usage(100, 100), limits), tokens(9, usage(20, 120))
malformed = [[1], "text", 7, {"last_token_usage": [1]}, {"last_token_usage": "text"}]
malformed += [
    {"last_token_usage": {"total_tokens": 5, name: value}}
    for name in ("total_tokens", "input_tokens", "cached_input_tokens", "output_tokens")
    for value in ("?", [1], True)
]
malformed += [usage(value) for value in ("5", {}, -1, 1.5, float("nan"), float("inf"), 10 ** 400)]
malformed += [{**usage(5), "total_token_usage": value} for value in ([1], {"total_tokens": [1]})]


def check_malformed(index):
    info = malformed[index]
    status = read(f"counts-{index}", [header, before, tokens(5, info), after])
    assert (status["entries"], status["unreadableEntries"], status["totalTokens"]) == (2, 1, 120), (info, status)
    assert status["resetWindows"]["primary"]["usedPercent"] == 0, (info, status)
    assert status["limitsObservedAt"] == "2020-05-06T09:01:00.000Z", (info, status)


with ThreadPoolExecutor(4) as pool:
    list(pool.map(check_malformed, range(len(malformed))))

# With nothing readable left the reading is unavailable, which differs from an empty folder.
status = read("only-malformed", [header, tokens(5, [1])])
assert (status["entries"], status["unreadableEntries"]) == (0, 1), status
assert status["cacheReadPressure"]["level"] == "unknown", status
assert status["cacheReadPressure"]["detail"] == "No token row could be read.", status
assert status["resetWindows"]["primary"] is None, status

# A missing or null part is not malformed, and neither is the row after a compaction.
status = read("missing", [
    header, before, tokens(2, None), tokens(3, {}), tokens(4, {"last_token_usage": None}),
    row("event_msg", 5, type="token_count"), tokens(6, {"last_token_usage": {"total_tokens": 20}}),
    tokens(7, {**usage(500, 120, input_tokens=0), "model_context_window": 1000}),
])
assert (status["entries"], status["unreadableEntries"], status["totalTokens"]) == (3, 0, 120), status
assert status["contextWindowPercent"] == 50, status

# A malformed row between a row and its copy does not make the copy count again.
status = read("copied", [header, before, tokens(5, [1]), tokens(6, usage(100, 100))])
assert (status["entries"], status["unreadableEntries"], status["totalTokens"]) == (1, 1, 100), status

# Fields that name or group a row fall back to the last usable value and keep its counts.
for index, value in enumerate(([1], {"a": 1}, True)):
    window = {"used_percent": [value], "window_minutes": "300", "resets_at": [value]}
    status = read(f"names-{index}", [
        header, row("turn_context", 2, turn_id="turn", cwd=value, model=value), row("turn_context", 2, turn_id=value),
        row("event_msg", 3, type="exec_command_end", turn_id=value),
        {**tokens(4, {**usage(100), "model_context_window": value}, turn_id=value), "timestamp": value},
        tokens(5, usage(20), {"primary": window, "plan_type": value}),
    ])
    session = status["sessionAutopsies"][0]
    assert (session["id"], session["project"], session["model"]) == ("demo", "App", "demo-model"), status
    assert (session["commandCount"], status["totalTokens"], status["unreadableEntries"]) == (1, 120, 0), status
    assert status["contextWindowPercent"] is None, status
    unavailable = {"usedPercent": None, "windowMinutes": None, "resetsAt": None}
    assert (status["resetWindows"]["primary"], status["planType"]) == (unavailable, None), status

    status = read(f"header-{index}", [
        row("session_meta", 0, id=value, forked_from_id=value, cwd=value, model=value), after
    ])
    session = status["sessionAutopsies"][0]
    assert (session["id"], session["project"], session["model"]) == ("file", None, "unknown"), status
    assert status["totalTokens"] == 20, status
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
