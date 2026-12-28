#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="myPins"
APP_RELEASE_VERSION="${MYPINS_VERSION:-0.6.53}"
APP_VERSION="${APP_RELEASE_VERSION%%-*}"
APP_BUILD_NUMBER="${MYPINS_BUILD_NUMBER:-1}"
DIST_DIR="$ROOT_DIR/dist"
FINAL_APP="$DIST_DIR/${APP_NAME}.app"

if [[ ! "$APP_RELEASE_VERSION" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-beta\.[1-9][0-9]*)?$ || ! "$APP_BUILD_NUMBER" =~ ^[0-9]+$ ]]; then
    echo "Expected MAJOR.MINOR.PATCH, optionally followed by -beta.N, and a numeric build number." >&2
    exit 1
fi

cd "$ROOT_DIR"
swift build -c release "$@"
BUILD_DIR="$(swift build -c release "$@" --show-bin-path)"

mkdir -p "$DIST_DIR"
STAGE_DIR="$(mktemp -d "$DIST_DIR/.mypins-build.XXXXXX")"
cleanup() {
    if [[ -e "$STAGE_DIR/previous.app" && ! -e "$FINAL_APP" ]]; then
        if ! mv "$STAGE_DIR/previous.app" "$FINAL_APP"; then
            echo "Previous app is at $STAGE_DIR/previous.app" >&2
            return
        fi
    fi
    rm -rf -- "$STAGE_DIR"
}
trap cleanup EXIT
APP_BUNDLE="$STAGE_DIR/${APP_NAME}.app"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"
for lang in en fr de es it uk zh-Hans ja; do
    catalog="$ROOT_DIR/iOS/Shared/$lang.lproj/Localizable.strings"
    plutil -lint "$catalog"
    mkdir -p "$APP_BUNDLE/Contents/Resources/$lang.lproj"
    cp "$catalog" "$APP_BUNDLE/Contents/Resources/$lang.lproj/"
done

cp "$BUILD_DIR/$APP_NAME" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
chmod +x "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
cp -R "$ROOT_DIR/Sources/MyPinsCore/StreamSupport" "$APP_BUNDLE/Contents/Resources/StreamSupport"
cp -R "$ROOT_DIR/Browser" "$APP_BUNDLE/Contents/Resources/Browser"
cp "$ROOT_DIR/LICENSE" "$APP_BUNDLE/Contents/Resources/LICENSE"

iconset="$STAGE_DIR/myPins.iconset"
mkdir "$iconset"
for size in 16 32 128 256 512; do
    pixels_2x=$((size * 2))
    sips -z "$size" "$size" "$ROOT_DIR/Assets/myPins.png" \
        --out "$iconset/icon_${size}x${size}.png" >/dev/null
    sips -z "$pixels_2x" "$pixels_2x" "$ROOT_DIR/Assets/myPins.png" \
        --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$APP_BUNDLE/Contents/Resources/myPins.icns"

cat > "$APP_BUNDLE/Contents/Info.plist" << PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>UTExportedTypeDeclarations</key>
    <array><dict>
        <key>UTTypeIdentifier</key><string>org.mypins.collection-item</string>
        <key>UTTypeConformsTo</key><array><string>public.data</string></array>
    </dict></array>
    <key>CFBundleURLTypes</key>
    <array><dict>
        <key>CFBundleURLName</key><string>org.mypins.capture</string>
        <key>CFBundleURLSchemes</key><array><string>mypins</string></array>
    </dict></array>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>myPins</string>
    <key>CFBundleIconFile</key>
    <string>myPins.icns</string>
    <key>CFBundleIdentifier</key>
    <string>org.mypins.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>myPins</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$APP_VERSION</string>
    <key>myPinsReleaseVersion</key>
    <string>$APP_RELEASE_VERSION</string>
    <key>CFBundleVersion</key>
    <string>$APP_BUILD_NUMBER</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSFaceIDUsageDescription</key>
    <string>Authenticate to recover your encrypted myPins vault.</string>
</dict>
</plist>
PLIST

swift "$ROOT_DIR/scripts/check-localization.swift" "$APP_BUNDLE/Contents/Resources"
codesign --force --deep --sign - "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"

if [[ -e "$FINAL_APP" ]]; then
    mv "$FINAL_APP" "$STAGE_DIR/previous.app"
fi
mv "$APP_BUNDLE" "$FINAL_APP"

echo "Built $FINAL_APP"
echo "Run with: open \"$FINAL_APP\""
