#!/bin/zsh
# App Store screenshots for the iOS 27 / macOS 27 design, from sample data only. Nothing is uploaded.
#
#   SIMULATOR=<booted iOS simulator UDID> zsh AppStore/Screenshots/2027-01-ios27/capture.zsh [ios|mac|frame|all]
#
# ios:   native iPhone 6.9" (1320x2868) and iPad 13" (2064x2752) renders from CodexiOSStoreRenderTests.
# mac:   real frontmost windows from MacStoreCaptureTests, captured with screencapture.
# frame: Apple Frames device frames and captions (copy/<family>.json) with asc-screens into framed/,
#        then asc-screens --check on each family. The Mac set uses the desktop layout.
# Every phase builds its pictures in a staging folder beside this script. They replace the previous
# set only when each requested family is complete, so a failed run leaves the old pictures as they were.
# Optional: BUILD_WRAPPER (for example a build queue command ending in "--"), DERIVED_DATA,
#           ASC_SCREENS (asc-screens executable), ASC_SCREENS_FRAMES_BIN (Apple Frames CLI).
set -euo pipefail
here=${0:A:h}
repo=${here:h:h:h}
phase=${1:-all}
derived=${DERIVED_DATA:-$repo/.build/store-derived-data}
asc_screens=${ASC_SCREENS:-asc-screens}
wrapper=(${=BUILD_WRAPPER:-})
staging=""
watcher=""
replacing=()
cd "$repo"

fail() { print -u2 -r -- "capture.zsh: $1"; exit 1; }

clean_up() {
  # A part that runs beside the script ends with the same traps, and this is not its folder.
  ((ZSH_SUBSHELL == 0)) || return 0
  local folder
  if [[ -n $watcher ]]; then
    touch "$staging/shots/finished"
    wait $watcher || true
    watcher=""
  fi
  # Only a replacement that stopped halfway leaves names here. The previous pictures go back.
  for folder in $replacing; do
    if [[ -d "$staging/previous/$folder" ]]; then
      rm -rf "$here/$folder"
      mv "$staging/previous/$folder" "$here/$folder"
    elif [[ ! -e "$staging/$folder" ]]; then
      # It had no previous set, and the new one is in place already.
      rm -rf "$here/$folder"
    fi
  done
  replacing=()
  [[ -z $staging ]] || rm -rf "$staging"
  staging=""
}
trap clean_up EXIT
# zsh leaves out the EXIT trap when a failed command inside a function ends the script.
trap 'clean_up; exit 1' ZERR
trap 'exit 130' INT
trap 'exit 143' TERM

# fail_with_log <log>: the end of the log, and where the whole log stays after the staging folder is gone.
fail_with_log() {
  local kept; kept=$(mktemp "${TMPDIR:-/tmp}/codexex-${1:t:r}-log.XXXXXX")
  cp "$1" "$kept"
  tail -30 "$1"
  fail "The build failed. The whole log is in $kept"
}

require_tools() {
  local tool
  for tool in "$@"; do
    command -v "$tool" >/dev/null || fail "$tool is missing. Nothing was replaced."
  done
}

# The captions name every scene of a family, so they also tell which pictures a set needs.
scene_names() {
  python3 -c '
import json, sys
family = sys.argv[2]
scenes = json.load(open(sys.argv[1], encoding="utf-8"))["en-US"]["scenes"]
print("\n".join(sorted(key.split("/", 1)[1] for key in scenes if key.startswith(family + "/"))))
' "$here/copy/$1.json" "$1"
}

# check_set <folder> <family> [<width>x<height>]
check_set() {
  local expected found picture size
  expected=$(scene_names "$2")
  found=$(cd "$1" 2>/dev/null && print -rl -- *.png(N)) || found=""
  [[ -n $expected && $found == "$expected" ]] \
    || fail "The $2 set in $1 is not complete. Expected: ${expected//$'\n'/, }. Found: ${found//$'\n'/, }."
  for picture in "$1"/*.png; do
    size=$(magick identify -format '%wx%h' "$picture") || fail "$picture cannot be read."
    [[ $size == <1->x<1-> && $size == "${3:-$size}" ]] || fail "$picture is $size and not ${3:-a picture}."
  done
}

# replace_sets <raw|framed>/<family>...
replace_sets() {
  local folder
  for folder in "$@"; do mkdir -p "$staging/previous/${folder:h}" "$here/${folder:h}"; done
  replacing=("$@")
  for folder in "$@"; do
    [[ ! -e "$here/$folder" ]] || mv "$here/$folder" "$staging/previous/$folder"
    mv "$staging/$folder" "$here/$folder"
  done
  replacing=()
}

capture_ios() {
  # The store render test writes raw/<family>/<NN-name>.png at native size.
  TEST_RUNNER_CODEXEX_STORE_CAPTURE=1 TEST_RUNNER_CODEXEX_STORE_RENDER_OUTPUT="$staging/raw" \
  TEST_RUNNER_CODEXEX_STORE_APPEARANCE=dark TEST_RUNNER_CODEXEX_STORE_FAMILY=all \
  TEST_RUNNER_CODEXEX_STORE_IPHONE_SIZE=large \
  $wrapper xcodebuild -project CodexMeter.xcodeproj -scheme CodexMeteriOSStoreScreens \
    -destination "id=$SIMULATOR" -derivedDataPath "$derived/ios" -jobs 4 \
    -only-testing:CodexMeteriOSTests/CodexiOSStoreRenderTests/testCaptureAppStoreScreenshots \
    -parallel-testing-enabled NO -collect-test-diagnostics never \
    CODEXEX_STORE_APPEARANCE=dark CODEXEX_STORE_FAMILY=all CODEXEX_STORE_IPHONE_SIZE=large \
    CODE_SIGNING_ALLOWED=NO test > "$staging/ios.log" 2>&1 || fail_with_log "$staging/ios.log"
  local family f
  for family in iphone ipad; do
    for f in "$staging/raw/$family"/*.png(N); do magick "$f" -alpha off PNG24:"$f"; done
  done
  check_set "$staging/raw/iphone" iphone 1320x2868
  check_set "$staging/raw/ipad" ipad 2064x2752
}

# Mac: MacStoreCaptureTests shows each scene as a real, frontmost window on the built-in display,
# run through SwiftPM so the windows belong to a foreground process. This shell takes each capture
# with screencapture, which needs the Screen Recording permission of the terminal running it.
capture_mac() {
  local shots="$staging/shots" f; mkdir -p "$shots"
  (
    local request name id target
    while [[ ! -e "$shots/finished" ]]; do
      for request in "$shots"/*.request(N); do
        name=${request:t:r}; id=$(sed -n 1p "$request"); target=$(sed -n 2p "$request")
        if [[ $target == region* ]]; then
          # Popovers refuse window capture; the test puts a plain backdrop behind and reports the body's region.
          screencapture -R "${target#region }" -x -t png "$shots/$name.tmp.png" || true
        else
          screencapture -l "$id" -x -t png "$shots/$name.tmp.png" || true
        fi
        [[ -f "$shots/$name.tmp.png" ]] && mv "$shots/$name.tmp.png" "$shots/$name.png"
        print -r -- "$name $target $(sed -n 3p "$request")"
        mv "$request" "$request.taken"
      done
      sleep 0.5
    done
  ) &
  watcher=$!
  CODEXEX_MAC_STORE_CAPTURE=1 CODEXEX_MAC_STORE_OUTPUT="$shots" \
    swift test -j 4 --scratch-path "$derived/spm" --filter MacStoreCaptureTests > "$staging/mac.log" 2>&1 ||
    fail_with_log "$staging/mac.log"
  touch "$shots/finished"; wait $watcher || fail "The window captures stopped early."
  watcher=""
  mkdir -p "$staging/raw/mac"
  for f in "$shots"/0*.png(N); do cp "$f" "$staging/raw/mac/"; done
  # The menu-bar popover is a small, fixed-size panel: enlarge it 1.4x so it reads at store size.
  for f in "$staging/raw/mac"/0[12]-*.png(N); do
    magick "$f" -filter Lanczos -resize 140% -alpha off PNG24:"$f"
  done
  check_set "$staging/raw/mac" mac
}

# frame <folder with the raw sets>
frame() {
  local raw=$1
  check_set "$raw/iphone" iphone 1320x2868
  check_set "$raw/ipad" ipad 2064x2752
  check_set "$raw/mac" mac
  # The built Mac app supplies the menu-bar name and its real icon; the logo is the fallback.
  local app_args=(--mac-app "$derived/mac/Build/Products/Debug/Codexex.app")
  [[ -d "$derived/mac/Build/Products/Debug/Codexex.app" ]] || app_args=(--mac-app "$repo/branding/codexex-logo.png" --mac-app-name Codexex)
  local -A kinds=(iphone iphone-latest ipad ipad-latest mac mac)
  local -A sizes=(iphone 1320x2868 ipad 2064x2752 mac 2880x1800)
  local family extra
  for family in iphone ipad mac; do
    # The menu-bar clock shows the capture time, matching the times inside the app.
    extra=(); [[ $family == mac ]] && extra=($app_args --mac-style desktop
      --mac-clock "$(date -r "$raw/mac/01-quota.png" '+%a %-d %b %-H:%M')")
    "$asc_screens" "$raw" --kind $kinds[$family] --template title-top --copy-file "$here/copy/$family.json" \
      --locale en-US --background '#111713,#18261D,#20382A' --frame-color Silver \
      --output-root "$staging/asc_out/$family" $extra
    mkdir -p "$staging/framed/$family"
    cp "$staging/asc_out/$family/en-US/$family/"*.png "$staging/framed/$family/"
    check_set "$staging/framed/$family" "$family" $sizes[$family]
    "$asc_screens" --check "$staging/framed/$family"
  done
}

ios_tools=(${wrapper[1]:-xcodebuild} xcodebuild magick python3)
mac_tools=(swift screencapture magick python3)
frame_tools=("$asc_screens" magick python3)
case $phase in
  ios) require_tools $ios_tools;;
  mac) require_tools $mac_tools;;
  frame) require_tools $frame_tools;;
  all) require_tools $ios_tools $mac_tools $frame_tools;;
  *) print -u2 "Use ios, mac, frame or all"; exit 2;;
esac
[[ $phase != (ios|all) ]] || : "${SIMULATOR:?Set SIMULATOR to a booted iOS simulator UDID}"

# In this folder the finished sets can be moved into place, which copies nothing.
staging=$(mktemp -d "$here/.capture.XXXXXX")
mkdir "$staging/raw"
case $phase in
  ios) capture_ios; replace_sets raw/iphone raw/ipad;;
  mac) capture_mac; replace_sets raw/mac;;
  frame) frame "$here/raw"; replace_sets framed/iphone framed/ipad framed/mac;;
  all)
    capture_ios
    capture_mac
    frame "$staging/raw"
    replace_sets raw/iphone raw/ipad raw/mac framed/iphone framed/ipad framed/mac;;
esac
