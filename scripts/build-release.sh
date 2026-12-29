#!/bin/bash
set -euo pipefail

if [[ $# -ne 2 || ! "$1" =~ ^[A-Z0-9]{10}$ || -z "$2" || "$2" == -* ]]; then
  printf 'Usage: bash scripts/build-release.sh <Apple Team ID> <notarytool keychain profile>\n' >&2
  exit 2
fi

team_id="$1"
notary_profile="$2"
project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
release_dir="$project_root/.build/release"
mkdir -p "$release_dir"
work_dir="$(mktemp -d "$release_dir/.work.XXXXXX")"
trap 'rm -rf "$work_dir"' EXIT
archive="$work_dir/AILimit.xcarchive"
export_options="$work_dir/ExportOptions.plist"

cat > "$export_options" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>developer-id</string>
  <key>signingStyle</key><string>manual</string>
  <key>signingCertificate</key><string>Developer ID Application</string>
  <key>teamID</key><string>$team_id</string>
</dict>
</plist>
EOF

xcodebuild -project "$project_root/AILimit.xcodeproj" -scheme AILimit \
  -configuration Release -destination 'generic/platform=macOS' \
  -derivedDataPath "$work_dir/DerivedData" -archivePath "$archive" \
  CODE_SIGN_STYLE=Manual 'CODE_SIGN_IDENTITY=Developer ID Application' \
  "DEVELOPMENT_TEAM=$team_id" archive
xcodebuild -exportArchive -archivePath "$archive" \
  -exportOptionsPlist "$export_options" -exportPath "$work_dir/export"

app="$work_dir/export/AILimit.app"
submission_zip="$work_dir/notary-submission.zip"
ditto -c -k --keepParent "$app" "$submission_zip"
xcrun notarytool submit "$submission_zip" --keychain-profile "$notary_profile" --wait
xcrun stapler staple "$app"
codesign --verify --deep --strict --verbose=2 "$app"
spctl -a -vv "$app"

final_zip="$work_dir/AILimit.zip"
ditto -c -k --keepParent "$app" "$final_zip"
rm -rf "$release_dir/dSYMs"
mv "$archive/dSYMs" "$release_dir/dSYMs"
mv "$final_zip" "$release_dir/AILimit.zip"
printf '\nNotarized app: %s\nDebug symbols: %s\n' "$release_dir/AILimit.zip" "$release_dir/dSYMs"
