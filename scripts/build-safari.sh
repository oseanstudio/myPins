#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-or-later
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$root/dist"
stage="$(mktemp -d "$root/dist/Safari.XXXXXX")"
cp -R "$root/Browser" "$stage/Browser"
sips -z 128 128 "$root/Assets/myPins.png" --out "$stage/Browser/icon.png" >/dev/null
plutil -insert icons -json '{"128":"icon.png"}' "$stage/Browser/manifest.json"
plutil -convert json "$stage/Browser/manifest.json"
xcrun safari-web-extension-converter "$stage/Browser" --macos-only --swift \
  --app-name SaveToMyPins --bundle-identifier org.mypins.SaveToMyPins \
  --project-location "$stage" --copy-resources --no-open --no-prompt
sign=(CODE_SIGNING_ALLOWED=NO)
if [[ -n "${DEVELOPMENT_TEAM:-}" ]]; then
  sign=(CODE_SIGN_STYLE=Automatic "DEVELOPMENT_TEAM=$DEVELOPMENT_TEAM")
fi
xcodebuild -project "$stage/SaveToMyPins/SaveToMyPins.xcodeproj" -scheme SaveToMyPins \
  -configuration Release -derivedDataPath "$stage/Products" -destination 'generic/platform=macOS' \
  "${sign[@]}" build
echo "$stage/Products/Build/Products/Release/SaveToMyPins.app"
