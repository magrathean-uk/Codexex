#!/usr/bin/env bash
# Tests compare-release-versions.py with made-up build settings, so it needs no Xcode.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

fail() {
  echo "check-release-versions: $*" >&2
  exit 1
}

# Every number below is "<version> <build>".
write_spec() {
  local shared="$1" ios="$2" widgets="$3"
  cat >"$tmp_dir/project.yml" <<YAML
settings:
  base:
    MARKETING_VERSION: ${shared% *}
    CURRENT_PROJECT_VERSION: ${shared#* }
targets:
  CodexMeterApp:
    type: application
  CodexMeteriOS:
    settings:
      base:
        MARKETING_VERSION: ${ios% *}
        CURRENT_PROJECT_VERSION: ${ios#* }
  CodexMeterWidgets:
    settings:
      base:
        MARKETING_VERSION: ${widgets% *}
        CURRENT_PROJECT_VERSION: ${widgets#* }
  CodexexXPCService:
    type: xpc-service
YAML
}

row() {
  printf '{"target":"%s","buildSettings":{"MARKETING_VERSION":"%s","CURRENT_PROJECT_VERSION":"%s"}}' \
    "$1" "${2% *}" "${2#* }"
}

write_settings() {
  printf '[%s]\n' "$(row CodexMeterApp "$1")" >"$tmp_dir/mac.json"
  printf '[%s,%s]\n' "$(row CodexMeteriOS "$2")" "$(row CodexMeterWidgets "$3")" >"$tmp_dir/ios.json"
}

compare() {
  python3 "$repo_root/Scripts/compare-release-versions.py" "$@" 2>&1
}

accepts() {
  local output
  output="$(compare "$tmp_dir/project.yml" "$tmp_dir/mac.json" "$tmp_dir/ios.json")" ||
    fail "$1 was rejected: $output"
}

rejects() {
  local reason="$1" expected="$2" output
  if output="$(compare "$tmp_dir/project.yml" "$tmp_dir/mac.json" "$tmp_dir/ios.json")"; then
    fail "$reason was accepted"
  fi
  [[ "$output" == *"$expected"* ]] || fail "$reason was rejected for another reason: $output"
}

now="2030.1.0 40"

write_spec "$now" "$now" "$now"
write_settings "$now" "$now" "$now"
accepts "one version everywhere"

# iOS and its widgets agree with each other and with the generated project, but not with the Mac app.
for other in "2030.2.0 40" "2030.1.0 41"; do
  write_spec "$now" "$other" "$other"
  write_settings "$now" "$other" "$other"
  rejects "iOS and widgets at $other" "project.yml gives CodexMeteriOS"
done

write_spec "$now" "$now" "2030.1.0 41"
write_settings "$now" "$now" "2030.1.0 41"
rejects "widgets at another build" "project.yml gives CodexMeterWidgets"

# project.yml is right, but one target of the generated project is older.
write_spec "$now" "$now" "$now"
for old in "2030.0.0 40" "2030.1.0 39"; do
  write_settings "$old" "$now" "$now"
  rejects "a stale Mac app at $old" "CodexMeterApp has"
  write_settings "$now" "$old" "$now"
  rejects "a stale iOS app at $old" "CodexMeteriOS has"
  write_settings "$now" "$now" "$old"
  rejects "stale widgets at $old" "CodexMeterWidgets has"
done

# The generated project agrees, but project.yml has moved on for iOS alone.
write_spec "$now" "2030.1.0 41" "2030.1.0 41"
write_settings "$now" "$now" "$now"
rejects "an iOS build changed only in project.yml" "project.yml gives CodexMeteriOS"

for malformed in "2030.1 40" "2030.1.0-beta 40" "2030.1.0 0" "2030.1.0 4x"; do
  write_spec "$malformed" "$malformed" "$malformed"
  write_settings "$malformed" "$malformed" "$malformed"
  rejects "malformed $malformed" "invalid shared"
  write_spec "$now" "$now" "$now"
  write_settings "$now" "$now" "$malformed"
  rejects "generated $malformed" "invalid Release"
done

write_settings "$now" "$now" "$now"
printf '[]\n' >"$tmp_dir/ios.json"
rejects "missing iOS settings" "invalid Release MARKETING_VERSION for CodexMeteriOS"

echo "Release version checks passed"
