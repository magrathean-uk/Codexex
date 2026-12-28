#!/usr/bin/env bash
set -euo pipefail

sessions_dir="${CODEXEX_SESSIONS_DIR:-${CODEX_HOME:-$HOME/.codex}/sessions}"
max_files="${CODEXEX_STATUS_MAX_FILES:-120}"

python3 -I - "$sessions_dir" "$max_files" <<'PY'
import json
import os
import sys
from datetime import datetime, timezone

root = sys.argv[1]
try:
    max_files = max(1, int(sys.argv[2]))
except Exception:
    max_files = 120
today = datetime.now().date()
totals = {
    "entries": 0,
    "totalTokens": 0,
    "todayTokens": 0,
    "weekTokens": 0,
    "inputTokens": 0,
    "cachedInputTokens": 0,
    "outputTokens": 0,
    "projects": {},
    "models": {},
    "sessions": {},
}
latest_rate_limits = None
latest_rate_limits_at = None
latest_context_window_percent = None
latest_context_window_at = None

def iso_from_epoch(value):
    try:
        return datetime.fromtimestamp(float(value), timezone.utc).isoformat()
    except Exception:
        return None

def window_summary(window):
    if not isinstance(window, dict):
        return None
    return {
        "usedPercent": window.get("used_percent"),
        "windowMinutes": window.get("window_minutes"),
        "resetsAt": iso_from_epoch(window.get("resets_at")),
    }

paths = []
for base, _, files in os.walk(root):
    for name in files:
        if not name.endswith(".jsonl"):
            continue
        path = os.path.join(base, name)
        try:
            paths.append((os.path.getmtime(path), os.path.getsize(path), path))
        except OSError:
            continue

def uncached_tokens(usage):
    # Every request sends the whole session again, so a limit counts tokens without the cached input.
    return max(0, usage["inputTokens"] - usage["cachedInputTokens"]) + usage["outputTokens"]

def reported_total(usage):
    # Without a total, the input and the output add up to it. With none of the three, or with a count
    # that is not a whole number, it stays unknown.
    if usage.get("total_tokens") is not None:
        return usage["total_tokens"]
    parts = [usage.get(name) for name in ("input_tokens", "cached_input_tokens", "output_tokens")]
    if any(part is not None and type(part) is not int for part in parts):
        return None
    given, _, output = parts
    if given is None and output is None:
        return None
    return max(0, given or 0) + max(0, output or 0)

rows = []
parent_of = {}

paths.sort(key=lambda item: (item[0], item[1], item[2]), reverse=True)

for _, _, path in paths[:max_files]:
    has_session_header = False
    cwd = None
    model = None
    turn_id = None
    command_counts_by_turn = {}
    cumulative_total = None
    session_id = os.path.splitext(os.path.basename(path))[0]
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as handle:
            for line in handle:
                try:
                    event = json.loads(line)
                except Exception:
                    continue
                if not isinstance(event, dict):
                    continue
                payload = event.get("payload") or {}
                if not isinstance(payload, dict):
                    continue
                # A forked session starts with its own header; the history it copies repeats the parent's.
                if event.get("type") == "session_meta" and not has_session_header:
                    has_session_header = True
                    session_id = payload.get("id") or session_id
                    if payload.get("forked_from_id") and isinstance(payload["forked_from_id"], str):
                        parent_of[path] = payload["forked_from_id"]
                    cwd = payload.get("cwd") or cwd
                    model = payload.get("model") or model
                if event.get("type") == "turn_context":
                    turn_id = payload.get("turn_id") or turn_id
                    cwd = payload.get("cwd") or cwd
                    model = payload.get("model") or model
                if payload.get("type") == "exec_command_end":
                    current_turn = payload.get("turn_id") or turn_id
                    if current_turn:
                        command_counts_by_turn[current_turn] = command_counts_by_turn.get(current_turn, 0) + 1
                    continue
                if payload.get("type") != "token_count":
                    continue
                info = payload.get("info") or {}
                usage = info.get("last_token_usage") or {}
                total = int(reported_total(usage) or 0)
                if total <= 0:
                    continue
                context_tokens = total
                # After a compaction the total only estimates the remaining context, with no input and no output.
                if usage.get("input_tokens") == 0 and usage.get("output_tokens") == 0:
                    total = 0
                previous_total = cumulative_total
                cumulative_total = reported_total(info.get("total_token_usage") or {})
                # Codex writes the row again when only the limits have changed.
                is_repeated = total > 0 and cumulative_total is not None and cumulative_total == previous_total
                input_tokens = int(usage.get("input_tokens") or 0)
                cached_input_tokens = int(usage.get("cached_input_tokens") or 0)
                output_tokens = int(usage.get("output_tokens") or 0)
                counts = None
                if cumulative_total is not None:
                    counts = (cumulative_total, input_tokens, cached_input_tokens, output_tokens, total)
                command_count = 0
                if not is_repeated:
                    # The session adds up all rows, so a command belongs to one row only.
                    command_count = command_counts_by_turn.pop(payload.get("turn_id") or turn_id, 0)
                rows.append({
                    "path": path,
                    "sessionID": session_id,
                    "cwd": cwd,
                    "model": model,
                    "stamp": str(event.get("timestamp") or ""),
                    "contextTokens": context_tokens,
                    "contextWindow": info.get("model_context_window"),
                    "rateLimits": payload.get("rate_limits") or event.get("rate_limits"),
                    "isRepeated": is_repeated,
                    "counts": counts,
                    "commandCount": command_count,
                    "totalTokens": total,
                    "inputTokens": input_tokens,
                    "cachedInputTokens": cached_input_tokens,
                    "outputTokens": output_tokens,
                })
    except OSError:
        continue

# Only the rows of a parent are compared, so no other session needs a set.
parent_rows = {parent: set() for parent in parent_of.values()}
for row in rows:
    if row["counts"] is not None and row["sessionID"] in parent_rows:
        parent_rows[row["sessionID"]].add(row["counts"])

for row in rows:
    # A forked session starts with a copy of its parent's rows, with new times. They count for the parent.
    parent = parent_of.get(row["path"])
    if parent != row["sessionID"] and row["counts"] in parent_rows.get(parent, ()):
        continue
    # A resumed session is the newest file while its readings are still old, so the time
    # of the reading decides. Codex writes it in one form that sorts as text.
    stamp = row["stamp"]
    if row["contextWindow"] and stamp >= (latest_context_window_at or ""):
        try:
            latest_context_window_percent = min(100, (row["contextTokens"] / float(row["contextWindow"])) * 100)
            latest_context_window_at = stamp
        except Exception:
            pass
    if isinstance(row["rateLimits"], dict) and stamp >= (latest_rate_limits_at or ""):
        latest_rate_limits = row["rateLimits"]
        latest_rate_limits_at = stamp
    if row["isRepeated"]:
        continue
    project = os.path.basename(row["cwd"]) if row["cwd"] else None
    model = row["model"]
    total = row["totalTokens"]
    session = totals["sessions"].setdefault(row["sessionID"], {
        "id": row["sessionID"],
        "project": project,
        "model": model or "unknown",
        "entries": 0,
        "commandCount": 0,
        "totalTokens": 0,
        "inputTokens": 0,
        "cachedInputTokens": 0,
        "outputTokens": 0,
    })
    totals["entries"] += 1
    session["entries"] += 1
    session["commandCount"] += row["commandCount"]
    for name in ("totalTokens", "inputTokens", "cachedInputTokens", "outputTokens"):
        totals[name] += row[name]
        session[name] += row[name]
    session["project"] = project or session["project"]
    session["model"] = model or session["model"]
    if stamp:
        try:
            day = datetime.fromisoformat(stamp.replace("Z", "+00:00")).astimezone().date()
        except Exception:
            day = None
        if day == today:
            totals["todayTokens"] += total
        if day and (today - day).days < 7:
            totals["weekTokens"] += total
    if project is not None:
        totals["projects"][project] = totals["projects"].get(project, 0) + total
    if model:
        totals["models"][model] = totals["models"].get(model, 0) + total

top_project = max(totals["projects"].items(), key=lambda item: item[1], default=(None, 0))
top_model = max(totals["models"].items(), key=lambda item: item[1], default=(None, 0))
sessions = sorted(totals["sessions"].values(), key=lambda item: item["totalTokens"], reverse=True)
session_autopsies = [
    {
        "id": session["id"],
        "project": session["project"],
        "model": session["model"],
        "entries": session["entries"],
        "commandCount": session["commandCount"],
        "totalTokens": session["totalTokens"],
        "cachedInputTokens": session["cachedInputTokens"],
        "outputTokens": session["outputTokens"],
        "totalSharePercent": round((session["totalTokens"] / totals["totalTokens"]) * 100, 1) if totals["totalTokens"] else 0,
    }
    for session in sessions[:5]
]
if totals["entries"] == 0:
    confidence = {"level": "unknown", "title": "Unknown confidence"}
elif any((session["project"] is None or session["model"] == "unknown") for session in sessions):
    confidence = {"level": "partial", "title": "Partial confidence"}
else:
    confidence = {"level": "high", "title": "High confidence"}
cache_hit_rate = (totals["cachedInputTokens"] / totals["inputTokens"]) if totals["inputTokens"] else 0
if totals["entries"] == 0:
    cache_pressure = {
        "level": "unknown",
        "cachedInputPercent": 0,
        "detail": "No token rows found.",
    }
elif uncached_tokens(totals) >= 50000 and cache_hit_rate >= 0.95:
    cache_pressure = {
        "level": "high",
        "cachedInputPercent": round(cache_hit_rate * 100, 1),
        "detail": "Watch repeated cache reads.",
    }
elif cache_hit_rate >= 0.40:
    cache_pressure = {
        "level": "medium",
        "cachedInputPercent": round(cache_hit_rate * 100, 1),
        "detail": "Moderate cache reads.",
    }
else:
    cache_pressure = {
        "level": "low",
        "cachedInputPercent": round(cache_hit_rate * 100, 1),
        "detail": "Cache reads look normal.",
    }
waste_signals = []
if cache_pressure["level"] == "high":
    waste_signals.append({
        "id": "high-cache-read",
        "kind": "highCacheRead",
        "title": "High cache read",
        "detail": f'{round(cache_hit_rate * 100):.0f}% of the input came from the cache. Long sessions send their history again with each request.',
    })
for session in sessions:
    if session["commandCount"] >= 10:
        waste_signals.append({
            "id": f'tool-loop-{session["id"]}',
            "kind": "toolLoop",
            "title": "Tool loop",
            "detail": f'{session["commandCount"]} shell/tool completions in one session.',
        })
        break
for session in sessions:
    if (
        "max" in session["model"].lower()
        and uncached_tokens(session) >= 50000
        and session["outputTokens"] / uncached_tokens(session) < 0.02
    ):
        waste_signals.append({
            "id": f'model-overkill-{session["model"]}',
            "kind": "modelOverkill",
            "title": "Model overkill",
            "detail": f'{session["model"]} used {uncached_tokens(session)} uncached tokens for a small output.',
        })
        break
reset_windows = {
    "primary": window_summary((latest_rate_limits or {}).get("primary")),
    "secondary": window_summary((latest_rate_limits or {}).get("secondary")),
}
print(json.dumps({
    "provider": "codex",
    "sessionsPath": root,
    "entries": totals["entries"],
    "totalTokens": totals["totalTokens"],
    "todayTokens": totals["todayTokens"],
    "weekTokens": totals["weekTokens"],
    "inputTokens": totals["inputTokens"],
    "cachedInputTokens": totals["cachedInputTokens"],
    "outputTokens": totals["outputTokens"],
    "cacheReadPressure": cache_pressure,
    "wasteSignals": waste_signals,
    "resetWindows": reset_windows,
    "planType": (latest_rate_limits or {}).get("plan_type"),
    "limitsObservedAt": latest_rate_limits_at,
    "contextWindowPercent": round(latest_context_window_percent, 1) if latest_context_window_percent is not None else None,
    "contextWindowObservedAt": latest_context_window_at,
    "allSessions": len(sessions),
    "sessionAutopsies": session_autopsies,
    "attributionConfidence": confidence,
    "topProject": top_project[0],
    "topModel": top_model[0],
}, separators=(",", ":")))
PY
