#!/bin/zsh
# App Store screenshots for the iOS 27 / macOS 27 design, from sample data only. Nothing is uploaded.
#
#   SIMULATOR=<booted iOS simulator UDID> zsh AppStore/Screenshots/2027-01-ios27/capture.zsh [capture|frame|all]
#
# capture: native iPhone 6.9" (1320x2868) and iPad 13" (2064x2752) renders from
#          CodexiOSStoreRenderTests, and Mac renders from the macOS render tests, into raw/.
# frame:   Apple Frames device frames and captions (copy/<family>.json) with asc-screens into framed/,
#          then asc-screens --check on each family.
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

capture() {
  : "${SIMULATOR:?Set SIMULATOR to a booted iOS simulator UDID}"
  local scratch; scratch=$(mktemp -d "${TMPDIR:-/tmp}/codexex-store.XXXXXX")
  rm -rf "$here/raw"; mkdir -p "$here/raw/mac"
  # iPhone and iPad: the store render test writes raw/<family>/<NN-name>.png at native size.
  TEST_RUNNER_CODEXEX_STORE_CAPTURE=1 TEST_RUNNER_CODEXEX_STORE_RENDER_OUTPUT="$here/raw" \
  TEST_RUNNER_CODEXEX_STORE_APPEARANCE=dark TEST_RUNNER_CODEXEX_STORE_FAMILY=all \
  TEST_RUNNER_CODEXEX_STORE_IPHONE_SIZE=large \
  $wrapper xcodebuild -project CodexMeter.xcodeproj -scheme CodexMeteriOSStoreScreens \
    -destination "id=$SIMULATOR" -derivedDataPath "$derived/ios" -jobs 4 \
    -only-testing:CodexMeteriOSTests/CodexiOSStoreRenderTests/testCaptureAppStoreScreenshots \
    -parallel-testing-enabled NO -collect-test-diagnostics never \
    CODEXEX_STORE_APPEARANCE=dark CODEXEX_STORE_FAMILY=all CODEXEX_STORE_IPHONE_SIZE=large \
    CODE_SIGNING_ALLOWED=NO test > "$scratch/ios.log" 2>&1 || { tail -30 "$scratch/ios.log"; exit 1; }
  # Mac: the menu-bar window and setup screens from the macOS render tests (preview data).
  TEST_RUNNER_SETTINGS_DESIGN_RENDER_OUTPUT="$scratch" TEST_RUNNER_CODEXEX_RESET_RENDER_OUTPUT="$scratch" \
  $wrapper xcodebuild -project CodexMeter.xcodeproj -scheme CodexMeterApp -destination platform=macOS \
    -derivedDataPath "$derived/mac" -jobs 4 \
    -only-testing:CodexMeterAppTests/SettingsDesignRenderTests \
    -only-testing:CodexMeterAppTests/PopupReferenceRenderTests/testResetDashboardRendersPlusAndPro \
    -enableCodeCoverage NO CODE_SIGNING_ALLOWED=NO test > "$scratch/mac.log" 2>&1 || { tail -30 "$scratch/mac.log"; exit 1; }
  local -A mac=(
    01-quota codexex-mac-reset-plus
    02-weekly codexex-mac-reset-pro-weekly-only
    03-onboarding codexex-onboarding-welcome-dark
    04-sign-in codexex-onboarding-subscription-dark
    05-api-setup codexex-onboarding-api-dark
  )
  for name source in ${(kv)mac}; do
    magick "$scratch/$source.png" -background '#1E1E1E' -alpha remove -alpha off PNG24:"$here/raw/mac/$name.png"
  done
  for family in iphone ipad; do
    for f in "$here/raw/$family"/*.png; do magick "$f" -alpha off PNG24:"$f"; done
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
    extra=(); [[ $family == mac ]] && extra=($app_args)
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
  capture) capture;;
  frame) frame;;
  all) capture; frame;;
  *) print -u2 "Use capture, frame or all"; exit 2;;
esac
