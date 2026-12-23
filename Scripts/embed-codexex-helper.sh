#!/usr/bin/env bash
set -euo pipefail

repo_root="${PROJECT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source_binary="$DERIVED_FILE_DIR/codexex-helper/codexex-helper"
xpc_bundle_dir="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH/XPCServices/CodexexXPCService.xpc"
entitlements_file="$repo_root/AppStore/CodexexHelper.entitlements"
xpc_entitlements_file="$repo_root/AppStore/CodexexXPCService.entitlements"

sign_code() {
  local entitlements="$1"
  local target="$2"

  if [[ "${CODE_SIGNING_ALLOWED:-NO}" != "YES" ]]; then
    return
  fi

  local sign_identity="${EXPANDED_CODE_SIGN_IDENTITY:--}"
  set -- --force --sign "$sign_identity" --entitlements "$entitlements" --timestamp=none
  # Under the hardened runtime, a service without a team identity cannot load the app's framework.
  if [[ "$sign_identity" != "-" ]]; then
    set -- "$@" --options runtime
  fi

  codesign "$@" "$target"
}

install_helper() {
  local destination_dir="$1"
  local destination_binary="$destination_dir/codexex-helper"

  mkdir -p "$destination_dir"
  cp "$source_binary" "$destination_binary"
  chmod 755 "$destination_binary"
  sign_code "$entitlements_file" "$destination_binary"
}

# Only the XPC service starts the helper, so only its bundle holds one.
if [[ "${WRAPPER_EXTENSION:-}" == "xpc" ]]; then
  install_helper "$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH/Helpers"
  sign_code "$xpc_entitlements_file" "$TARGET_BUILD_DIR/$WRAPPER_NAME"
elif [[ -d "$xpc_bundle_dir/Contents" ]]; then
  install_helper "$xpc_bundle_dir/Contents/Helpers"
  sign_code "$xpc_entitlements_file" "$xpc_bundle_dir"
fi
