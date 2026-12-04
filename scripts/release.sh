#!/bin/bash
# Builds the distributable Bloom: Release build, Developer ID signature,
# notarized and stapled app inside a notarized and stapled DMG.
#
#   make release                 # uses MARKETING_VERSION from project.yml
#
# Needs a "Developer ID Application" certificate in the keychain and notary
# credentials stored once with:
#   xcrun notarytool store-credentials <profile> --apple-id <Apple ID> --team-id <team>
# The profile name defaults to "lumen"; override with NOTARY_PROFILE=...
set -euo pipefail
cd "$(dirname "$0")/.."

NOTARY_PROFILE="${NOTARY_PROFILE:-lumen}"
IDENTITY="${DEVELOPER_ID:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -1)}"
[[ -n "$IDENTITY" ]] || { echo "No Developer ID Application certificate found"; exit 1; }

VERSION=$(sed -n 's/^ *MARKETING_VERSION: *"\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' Converter/project.yml | head -1)
DERIVED="$HOME/Library/Caches/Converter/ReleaseDerivedData"
CLI_BUILD="$HOME/Library/Caches/Converter/CLIRelease"
WORK="$HOME/Library/Caches/Converter/release-$VERSION"
DIST="$PWD/dist"
APP="$WORK/Bloom.app"
DMG="$DIST/Bloom-$VERSION.dmg"

echo "Bloom $VERSION · $IDENTITY · notary profile $NOTARY_PROFILE"
rm -rf "$WORK" && mkdir -p "$WORK" "$DIST"

echo "→ Building app"
xcodebuild -project Converter/Converter.xcodeproj -scheme Converter -configuration Release \
    -derivedDataPath "$DERIVED" build 2>&1 | grep -E "error:|BUILD (SUCCEEDED|FAILED)"
echo "→ Building bloom command"
swift build -c release --arch arm64 --package-path Packages/ConverterCore --scratch-path "$CLI_BUILD" 2>&1 | tail -1
CLI="$(swift build -c release --arch arm64 --package-path Packages/ConverterCore --scratch-path "$CLI_BUILD" --show-bin-path)/bloom"

ditto "$DERIVED/Build/Products/Release/Bloom.app" "$APP"
mkdir -p "$APP/Contents/Helpers"
cp "$CLI" "$APP/Contents/Helpers/bloom"

echo "→ Signing"
sign() { codesign --force --timestamp --options runtime --sign "$IDENTITY" "$@"; }
# Inside out: nested code first, the app last.
sign --identifier io.github.astmirzhan.Bloom.cli "$APP/Contents/Helpers/bloom"
sign --entitlements Converter/QuickAction/QuickAction.entitlements "$APP/Contents/PlugIns/ConverterQuickAction.appex"
sign "$APP"
codesign --verify --deep --strict "$APP"

notarize() {
    local result id
    result=$(xcrun notarytool submit "$1" --keychain-profile "$NOTARY_PROFILE" --wait 2>&1) || true
    echo "$result" | grep -E "id:|status:" | sort -u
    echo "$result" | grep -q "status: Accepted" || {
        id=$(echo "$result" | sed -n 's/^ *id: //p' | head -1)
        echo "Notarization failed; see: xcrun notarytool log $id --keychain-profile $NOTARY_PROFILE"
        exit 1
    }
}

echo "→ Notarizing app"
ditto -c -k --keepParent "$APP" "$WORK/Bloom.zip"
notarize "$WORK/Bloom.zip"
xcrun stapler staple "$APP" >/dev/null

echo "→ Making DMG"
STAGE="$WORK/dmg"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/Bloom.app"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -volname "Bloom $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -quiet "$DMG"
codesign --force --timestamp --sign "$IDENTITY" "$DMG"

echo "→ Notarizing DMG"
notarize "$DMG"
xcrun stapler staple "$DMG" >/dev/null

spctl --assess --type open --context context:primary-signature -v "$DMG" 2>&1 | tail -1
shasum -a 256 "$DMG" | tee "$DMG.sha256"
echo "Done: $DMG"
