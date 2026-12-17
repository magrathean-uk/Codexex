#!/bin/zsh
# App Store screenshots for the iOS 27 / macOS 27 design, from sample data only. Nothing is uploaded.
#
#   SIMULATOR=<booted iOS simulator UDID> zsh AppStore/Screenshots/2027-01-ios27/capture.zsh [ios|mac|frame|all]
#
# ios:   native iPhone 6.9" (1320x2868) and iPad 13" (2064x2752) renders from CodexiOSStoreRenderTests.
# mac:   real frontmost windows from MacStoreCaptureTests, captured with screencapture.
# frame: Apple Frames device frames and captions (copy/<family>.json) with asc-screens into framed/,
#        then asc-screens --check on each family. The Mac set uses the desktop layout.
# Optional: BUILD_WRAPPER (for example a build queue command ending in "--"), DERIVED_DATA,
#           ASC_SCREENS (asc-screens executable), ASC_SCREENS_FRAMES_BIN (Apple Frames CLI).
set -euo pipefail
here=${0:A:h}
repo=${here:h:h:h}
phase=${1:-all}
derived=${DERIVED_DATA:-$repo/.build/store-derived-data}
asc_screens=${ASC_SCREENS:-asc-screens}
wrapper=(${=BUILD_WRAPPER:-})
cd "$repo"

capture_ios() {
  : "${SIMULATOR:?Set SIMULATOR to a booted iOS simulator UDID}"
  local scratch; scratch=$(mktemp -d "${TMPDIR:-/tmp}/codexex-store.XXXXXX")
  rm -rf "$here/raw/iphone" "$here/raw/ipad"
  # The store render test writes raw/<family>/<NN-name>.png at native size.
  TEST_RUNNER_CODEXEX_STORE_CAPTURE=1 TEST_RUNNER_CODEXEX_STORE_RENDER_OUTPUT="$here/raw" \
  TEST_RUNNER_CODEXEX_STORE_APPEARANCE=dark TEST_RUNNER_CODEXEX_STORE_FAMILY=all \
  TEST_RUNNER_CODEXEX_STORE_IPHONE_SIZE=large \
  $wrapper xcodebuild -project CodexMeter.xcodeproj -scheme CodexMeteriOSStoreScreens \
    -destination "id=$SIMULATOR" -derivedDataPath "$derived/ios" -jobs 4 \
    -only-testing:CodexMeteriOSTests/CodexiOSStoreRenderTests/testCaptureAppStoreScreenshots \
    -parallel-testing-enabled NO -collect-test-diagnostics never \
    CODEXEX_STORE_APPEARANCE=dark CODEXEX_STORE_FAMILY=all CODEXEX_STORE_IPHONE_SIZE=large \
    CODE_SIGNING_ALLOWED=NO test > "$scratch/ios.log" 2>&1 || { tail -30 "$scratch/ios.log"; exit 1; }
  for family in iphone ipad; do
    for f in "$here/raw/$family"/*.png; do magick "$f" -alpha off PNG24:"$f"; done
  done
  rm -rf "$scratch"
}

# Mac: MacStoreCaptureTests shows each scene as a real, frontmost window on the built-in display,
# run through SwiftPM so the windows belong to a foreground process. This shell takes each capture
# with screencapture, which needs the Screen Recording permission of the terminal running it.
capture_mac() {
  local scratch; scratch=$(mktemp -d "${TMPDIR:-/tmp}/codexex-mac-store.XXXXXX")
  local shots="$scratch/shots"; mkdir -p "$shots"
  (
    local request name id target
    while [[ ! -e "$shots/finished" ]]; do
      for request in "$shots"/*.request(N); do
        name=${request:t:r}; id=$(sed -n 1p "$request"); target=$(sed -n 2p "$request")
        if [[ $target == region* ]]; then
          # Popovers refuse window capture; the test puts a plain backdrop behind and reports the body's region.
          screencapture -R "${target#region }" -x -t png "$shots/$name.tmp.png"
        else
          screencapture -l "$id" -x -t png "$shots/$name.tmp.png"
        fi
        [[ -f "$shots/$name.tmp.png" ]] && mv "$shots/$name.tmp.png" "$shots/$name.png"
        print -r -- "$name $target $(sed -n 3p "$request")"
        mv "$request" "$request.taken"
      done
      sleep 0.5
    done
  ) &
  local watcher=$!
  CODEXEX_MAC_STORE_CAPTURE=1 CODEXEX_MAC_STORE_OUTPUT="$shots" \
    swift test -j 4 --scratch-path "$derived/spm" --filter MacStoreCaptureTests > "$scratch/mac.log" 2>&1 || {
      touch "$shots/finished"; wait $watcher; tail -30 "$scratch/mac.log"; exit 1; }
  touch "$shots/finished"; wait $watcher
  rm -rf "$here/raw/mac"; mkdir -p "$here/raw/mac"
  cp "$shots"/0*.png "$here/raw/mac/"
  # The menu-bar popover is a small, fixed-size panel: enlarge it 1.4x so it reads at store size.
  for f in "$here/raw/mac"/0[12]-*.png; do
    magick "$f" -filter Lanczos -resize 140% -alpha off PNG24:"$f"
  done
  rm -rf "$scratch"
}

frame() {
  rm -rf "$here/framed" "$here/.asc_out"
  # The built Mac app supplies the menu-bar name and its real icon; the logo is the fallback.
  local app_args=(--mac-app "$derived/mac/Build/Products/Debug/Codexex.app")
  [[ -d "$derived/mac/Build/Products/Debug/Codexex.app" ]] || app_args=(--mac-app "$repo/branding/codexex-logo.png" --mac-app-name Codexex)
  local -A kinds=(iphone iphone-latest ipad ipad-latest mac mac)
  local family extra
  for family in iphone ipad mac; do
    # The menu-bar clock shows the capture time, matching the times inside the app.
    extra=(); [[ $family == mac ]] && extra=($app_args --mac-style desktop
      --mac-clock "$(date -r "$here/raw/mac/01-quota.png" '+%a %-d %b %-H:%M')")
    "$asc_screens" "$here/raw" --kind $kinds[$family] --template title-top --copy-file "$here/copy/$family.json" \
      --locale en-US --background '#111713,#18261D,#20382A' --frame-color Silver \
      --output-root "$here/.asc_out/$family" $extra
    mkdir -p "$here/framed/$family"
    cp "$here/.asc_out/$family/en-US/$family/"*.png "$here/framed/$family/"
    "$asc_screens" --check "$here/framed/$family"
  done
  rm -rf "$here/.asc_out"
}

case $phase in
  ios) capture_ios;;
  mac) capture_mac;;
  frame) frame;;
  all) capture_ios; capture_mac; frame;;
  *) print -u2 "Use ios, mac, frame or all"; exit 2;;
esac
