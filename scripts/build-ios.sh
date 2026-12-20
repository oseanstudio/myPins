#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
dist="$root/dist"
stage="$(mktemp -d "${TMPDIR:-/tmp}/mypins-ios.XXXXXX")"
trap 'rm -rf -- "$stage"' EXIT

version="${MYPINS_IOS_VERSION:-0.6.37}"
if [[ "${GITHUB_REF:-}" == refs/tags/ios-v* ]]; then
    tag_version="${GITHUB_REF#refs/tags/ios-v}"
    version="${tag_version%%-*}"
fi
if ! [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "Invalid iOS version" >&2
    exit 1
fi
cd "$root/iOS"
xcodegen generate --spec project.yml

build() {
    xcodebuild -project myPinsMobile.xcodeproj -scheme "$1" -configuration Release \
        -destination 'generic/platform=iOS' -derivedDataPath "$stage/build" \
        CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
        MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="${GITHUB_RUN_NUMBER:-1}" build
}

build myPinsLiveContainer
build myPinsNative

products="$stage/build/Build/Products/Release-iphoneos"
guest="$products/myPinsLiveContainer.app"
native="$products/myPins.app"
[[ -d "$native/PlugIns/myPinsShare.appex" ]]
[[ ! -d "$guest/PlugIns" ]]
for app in "$guest" "$native"; do
    swift "$root/scripts/check-localization.swift" "$app"
    test -n "$(find "$app" -path '*/StreamSupport/mux.min.js' -print -quit)"
done
lipo "$guest/myPinsLiveContainer" -verify_arch arm64
[[ "$(plutil -extract CFBundleIdentifier raw "$guest/Info.plist")" == org.mypins.ios ]]
for bundle in "$guest" "$native" "$native/PlugIns/myPinsShare.appex"; do
    actual="$(plutil -extract CFBundleShortVersionString raw "$bundle/Info.plist")"
    if [[ "$actual" != "$version" ]]; then
        echo "Expected $version in $bundle, found $actual" >&2
        exit 1
    fi
done

mkdir -p "$stage/Payload" "$dist"
ditto "$guest" "$stage/Payload/myPins.app"
asset="myPins-iOS-LiveContainer.ipa"
(cd "$stage" && zip -q -r -y "$stage/$asset" Payload)
unzip -t "$stage/$asset"
mv -f "$stage/$asset" "$dist/$asset"
(cd "$dist" && shasum -a 256 "$asset" > "$asset.sha256")
