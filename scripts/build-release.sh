#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
dist="$root/dist"
asset="myPins-macOS-Universal.dmg"
stage="$(mktemp -d "${TMPDIR:-/tmp}/mypins-release.XXXXXX")"
mount=""
cleanup() {
    if [[ -n "$mount" ]]; then
        hdiutil detach "$mount" || hdiutil detach -force "$mount" || return
    fi
    rm -rf -- "$stage"
}
trap cleanup EXIT
mkdir "$stage/image"

for arch in x86_64 arm64; do
    "$root/scripts/build-app.sh" --arch "$arch" --disable-sandbox \
        -Xswiftc -module-cache-path -Xswiftc "$stage/module-cache-$arch"
    cp "$dist/myPins.app/Contents/MacOS/myPins" "$stage/myPins-$arch"
done

app="$stage/image/myPins.app"
ditto "$dist/myPins.app" "$app"
lipo -create "$stage/myPins-x86_64" "$stage/myPins-arm64" -output "$app/Contents/MacOS/myPins"
lipo "$app/Contents/MacOS/myPins" -verify_arch x86_64 arm64
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"

ln -s /Applications "$stage/image/Applications"
hdiutil create -ov -format UDZO -volname myPins -srcfolder "$stage/image" "$dist/$asset"
hdiutil verify "$dist/$asset"
mkdir "$stage/mount"
hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$stage/mount" "$dist/$asset"
mount="$stage/mount"
codesign --verify --deep --strict -R '=identifier = "org.mypins.app"' "$mount/myPins.app"
version="$("$mount/myPins.app/Contents/MacOS/myPins" --version)"
if [[ "$version" != "${MYPINS_VERSION:-0.6.29}" ]]; then
    echo "Unexpected version in packaged myPins app: $version" >&2
    exit 1
fi
echo "Verified macOS version $version"
[[ "$(plutil -extract CFBundleIconFile raw "$mount/myPins.app/Contents/Info.plist")" == myPins.icns ]]
[[ -s "$mount/myPins.app/Contents/Resources/myPins.icns" ]]
[[ "$(readlink "$mount/Applications")" == /Applications ]]
hdiutil detach "$mount"
mount=""
(cd "$dist" && shasum -a 256 "$asset" > "$asset.sha256")
