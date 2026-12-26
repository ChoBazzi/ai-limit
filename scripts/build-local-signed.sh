#!/bin/bash
set -euo pipefail

if [[ $# -ne 1 || -z "$1" || "$1" == "-" ]]; then
  printf 'Usage: bash scripts/build-local-signed.sh <code-signing certificate name or SHA-1>\n' >&2
  exit 2
fi

project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
derived_data="$project_root/.build/local-signed"
entitlements_dir="$(mktemp -d "${TMPDIR:-/tmp}/ailimit-local-signing.XXXXXX")"
trap 'rm -rf "$entitlements_dir"' EXIT

# Local certificates cannot authorize an Apple Team's App Group. Preserve each
# target's other entitlements, including the widget extension's sandbox.
cp "$project_root/App/AILimit.entitlements" "$entitlements_dir/AILimit.entitlements"
cp "$project_root/WidgetExtension/AILimitWidgets.entitlements" "$entitlements_dir/AILimitWidgets.entitlements"
for entitlements in "$entitlements_dir"/*.entitlements; do
  /usr/libexec/PlistBuddy -c 'Delete :com.apple.security.application-groups' "$entitlements"
done

# Xcode signs nested code as well as the bundles. With an empty Team, the
# existing snapshot reader rejects the .dev... App Group and uses app-only storage.
xcodebuild -project "$project_root/AILimit.xcodeproj" -scheme AILimit \
  -configuration Debug -destination 'platform=macOS' \
  -derivedDataPath "$derived_data" \
  CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=YES CODE_SIGN_STYLE=Manual \
  "CODE_SIGN_IDENTITY=$1" DEVELOPMENT_TEAM= \
  "AILIMIT_ENTITLEMENTS_DIR=$entitlements_dir" build

app="$derived_data/Build/Products/Debug/AILimit.app"
codesign --verify --deep --strict --verbose=2 "$app"
codesign --display --verbose=2 -r- "$app"
printf '\nSigned local app: %s\nApple Team App Group sharing is not enabled in this build.\n' "$app"
