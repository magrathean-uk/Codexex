#!/usr/bin/env bash
# Runs the store capture script with stand-ins for its tools, in a temporary folder. No build, no
# simulator, no screen capture, and the real pictures are not touched.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source_dir="$repo_root/AppStore/Screenshots/2027-01-ios27"
zsh -n "$source_dir/capture.zsh"

tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT
set_dir="$tmp_dir/repo/AppStore/Screenshots/2027-01-ios27"
mkdir -p "$set_dir" "$tmp_dir/bin" "$tmp_dir/logs"
cp "$source_dir/capture.zsh" "$set_dir/"
cp -R "$source_dir/copy" "$set_dir/"

# One stand-in plays every tool. A picture is only a PNG header here, and FAIL names what goes wrong.
cat >"$tmp_dir/bin/tool" <<'PY'
#!/usr/bin/env python3
import json
import os
import struct
import sys
import time
from pathlib import Path

name, args, fail = Path(sys.argv[0]).name, sys.argv[1:], os.environ.get("FAIL", "")
copy = Path(os.environ["COPY"])
sizes = {"iphone": (1320, 2868), "ipad": (2064, 2752), "mac": (2880, 1800)}


def write(path, size):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(b"\x89PNG\r\n\x1a\n" + struct.pack(">I4sII", 13, b"IHDR", *size) + b"new")


def size_of(path):
    return struct.unpack(">II", Path(path).read_bytes()[16:24])


def scenes(family):
    return [key.split("/")[1] for key in json.loads((copy / f"{family}.json").read_text())["en-US"]["scenes"]]


if name == "xcodebuild":
    raw = Path(os.environ["TEST_RUNNER_CODEXEX_STORE_RENDER_OUTPUT"])
    for family in ("iphone", "ipad"):
        for scene in scenes(family)[1 if fail == "ipad-scene" and family == "ipad" else 0:]:
            write(raw / family / scene, (10, 10) if fail == "ipad-size" and family == "ipad" else sizes[family])
        if fail == "ios-build":
            print("the first error\n" + "more output\n" * 100)
            sys.exit("the build failed")
elif name == "swift":
    shots = Path(os.environ["CODEXEX_MAC_STORE_OUTPUT"])
    if fail == "mac-build":
        print("the first error\n" + "more output\n" * 100)
        sys.exit("the build failed")
    if fail == "stop":
        # The parent is the capture script itself.
        os.kill(os.getppid(), 15)
        sys.exit(1)
    for scene in scenes("mac"):
        (shots / scene.replace(".png", ".request")).write_text("7\nwindow\nstate\n")
        deadline = time.time() + 5
        while not (shots / scene).exists():
            if time.time() > deadline:
                sys.exit("no capture arrived")
            time.sleep(0.05)
elif name == "screencapture":
    if fail == "screencapture":
        sys.exit("no permission")
    write(Path(args[-1]), (720, 1120))
elif name == "magick":
    if args[0] == "identify":
        print("%dx%d" % size_of(args[-1]), end="")
    elif fail == "convert" and "ipad" in args[0]:
        sys.exit("the conversion failed")
    elif not Path(args[0]).is_file():
        sys.exit("no such picture")
elif name == "asc-screens":
    family = Path(args[-1]).name if args[0] == "--check" else Path(args[args.index("--copy-file") + 1]).stem
    if args[0] == "--check":
        if fail == "last-check" and family == "mac":
            sys.exit("the check failed")
    else:
        root = Path(args[args.index("--output-root") + 1])
        for scene in scenes(family)[1 if fail == "last-frame" and family == "mac" else 0:]:
            assert (Path(args[0]) / family / scene).read_bytes()[24:] == b"new" or os.environ.get("OLD_RAW")
            write(root / "en-US" / family / scene, sizes[family])
elif name == "mv" and fail == "replace" and args[-1].endswith("framed/ipad") and ".capture." not in args[-1]:
    # Fails the first time only, so that the old set can go back.
    if not Path(os.environ["COPY"], "moved").exists():
        Path(os.environ["COPY"], "moved").touch()
        sys.exit("the move failed")
    os.execv("/bin/mv", ["mv", *args])
elif name == "mv":
    os.execv("/bin/mv", ["mv", *args])
PY
chmod +x "$tmp_dir/bin/tool"
for tool in xcodebuild swift screencapture magick asc-screens mv; do ln -s tool "$tmp_dir/bin/$tool"; done

# The variables that the script reads could name a real tool, so none is taken over from outside.
capture() {
  env -u ASC_SCREENS -u ASC_SCREENS_FRAMES_BIN -u BUILD_WRAPPER -u DERIVED_DATA ${asc_screens:+ASC_SCREENS="$asc_screens"} \
    PATH="$tmp_dir/bin:$PATH" COPY="$set_dir/copy" SIMULATOR=demo TMPDIR="$tmp_dir/logs" \
    zsh "$set_dir/capture.zsh" "$1" >"$tmp_dir/log" 2>&1
}

# Every old picture has the right name and size, and content that no new one has.
put_old_sets() {
  rm -rf "$set_dir/raw" "$set_dir/framed" "$set_dir/copy/moved"
  python3 - "$set_dir" <<'PY'
import json
import struct
import sys
from pathlib import Path

root = Path(sys.argv[1])
for family, size in (("iphone", (1320, 2868)), ("ipad", (2064, 2752)), ("mac", (2880, 1800))):
    for key in json.loads((root / "copy" / f"{family}.json").read_text())["en-US"]["scenes"]:
        for kind in ("raw", "framed"):
            path = root / kind / key
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(b"\x89PNG\r\n\x1a\n" + struct.pack(">I4sII", 13, b"IHDR", *size) + b"old")
PY
  rm -rf "$tmp_dir/before"
  cp -R "$set_dir" "$tmp_dir/before"
}

show_log_and_fail() {
  echo "$1" >&2
  cat "$tmp_dir/log" >&2
  exit 1
}

# Each case: the phase, what goes wrong, and a part of the message that tells the reason.
while IFS='|' read -r phase wrong message; do
  put_old_sets
  rm -f "$tmp_dir/logs/"*
  started=$SECONDS
  if FAIL="$wrong" OLD_RAW=1 capture "$phase"; then show_log_and_fail "$phase succeeded despite $wrong"; fi
  rm -f "$set_dir/copy/moved"
  diff -r "$tmp_dir/before" "$set_dir" >&2 || show_log_and_fail "$phase changed the old pictures after $wrong"
  test -z "$message" || grep -qF -- "$message" "$tmp_dir/log" || show_log_and_fail "$phase did not say why it failed after $wrong"
  if [[ $wrong == *-build ]]; then
    # Only the end is shown, and the rest must not be lost with the staging folder.
    log="$(sed -n 's/.*The whole log is in //p' "$tmp_dir/log")"
    grep -qF "the first error" "$log" || show_log_and_fail "$phase lost the log after $wrong"
  fi
  # The watcher of the window captures would keep the script running.
  ((SECONDS - started < 20)) || show_log_and_fail "$phase did not end after $wrong"
  test -z "$(pgrep -f "$set_dir/capture.zsh" || true)" || show_log_and_fail "$phase left a process after $wrong"
done <<'CASES'
ios|ios-build|the build failed
ios|convert|the conversion failed
ios|ipad-scene|The ipad set
ios|ipad-size|is 10x10 and not 2064x2752
mac|mac-build|the build failed
mac|screencapture|no capture arrived
mac|stop|
frame|last-frame|The mac set
frame|last-check|the check failed
frame|replace|the move failed
all|ios-build|the build failed
all|mac-build|the build failed
all|last-check|the check failed
CASES

# A set that did not exist before does not stay behind either.
put_old_sets
rm -r "$set_dir/raw/mac" "$tmp_dir/before/raw/mac"
if FAIL=replace capture all; then show_log_and_fail "all succeeded despite a failed move"; fi
rm -f "$set_dir/copy/moved"
diff -r "$tmp_dir/before" "$set_dir" >&2 || show_log_and_fail "a failed move left new pictures behind"

# A missing tool stops the run before the first build.
put_old_sets
rm "$tmp_dir/bin/asc-screens"
if asc_screens="$tmp_dir/bin/asc-screens" capture all; then show_log_and_fail "a missing tool was accepted"; fi
grep -qF "asc-screens is missing" "$tmp_dir/log" || show_log_and_fail "the missing tool was not named"
diff -r "$tmp_dir/before" "$set_dir"
ln -s tool "$tmp_dir/bin/asc-screens"

# A complete run replaces the requested sets and nothing else.
for phase in ios mac frame all; do
  put_old_sets
  OLD_RAW=$([[ $phase == frame ]] && echo 1 || true) capture "$phase" || show_log_and_fail "$phase failed"
  case $phase in
    ios) replaced="raw/ipad raw/iphone" ;;
    mac) replaced="raw/mac" ;;
    frame) replaced="framed/ipad framed/iphone framed/mac" ;;
    all) replaced="framed/ipad framed/iphone framed/mac raw/ipad raw/iphone raw/mac" ;;
  esac
  changed="$(cd "$set_dir" && grep -rl new raw framed | xargs -n1 dirname | sort -u | xargs)"
  test "$changed" = "$replaced" || show_log_and_fail "$phase replaced $changed"
  test -z "$(cd "$set_dir" && grep -rL new $replaced)" || show_log_and_fail "$phase kept old pictures"
  test "$(cd "$set_dir" && find raw framed -type f | wc -l)" -eq "$(cd "$tmp_dir/before" && find raw framed -type f | wc -l)"
  test "$(ls -A "$set_dir" | xargs)" = "$(ls -A "$tmp_dir/before" | xargs)" || show_log_and_fail "$phase left files behind"
done

echo "Store capture checks passed"
