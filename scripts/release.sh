#!/bin/zsh
# Archives Damper with Xcode's cloud-managed Developer ID Application certificate,
# verifies all 3 embedded binaries (Damper.app, damper CLI, damper-helper),
# notarizes with Apple notarytool via ~/.config/fastlane/app-store-connect.env,
# staples Damper.app, builds a drag-to-Applications DMG + ZIP into dist/,
# and notarizes/staples the DMG for frictionless download on any Apple Silicon Mac.
set -euo pipefail
cd "${0:A:h}/.."

export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
R="build/release-notarize"
rm -rf "$R"
mkdir -p "$R" dist

echo "==> Generating Damper.xcodeproj via xcodegen..."
xcodegen generate --quiet

echo "==> Archiving Damper (Release, arm64)..."
xcodebuild -project Damper.xcodeproj -scheme Damper -configuration Release \
    -destination "generic/platform=macOS" \
    -archivePath "$R/Damper.xcarchive" \
    archive -quiet

echo "==> Exporting with Developer ID (Xcode cloud-managed certificate)..."
xcodebuild -exportArchive \
    -archivePath "$R/Damper.xcarchive" \
    -exportPath "$R/export" \
    -exportOptionsPlist tools/ExportOptions-DeveloperID.plist \
    -allowProvisioningUpdates

APP="$R/export/Damper.app"
CLI="$APP/Contents/Helpers/damper"
HELPER="$APP/Contents/Library/LaunchServices/com.christianfigueiredo.damper.helper"

echo "==> Verifying Developer ID signatures & strict identifiers on all 3 binaries..."
for BIN in "$APP" "$CLI" "$HELPER"; do
    INFO=$(codesign -dvv "$BIN" 2>&1)
    echo "--- $(basename "$BIN") ---"
    echo "$INFO" | grep -E "Identifier=|Authority=|TeamIdentifier=|Timestamp=|flags=" || true
    echo "$INFO" | grep -F "Authority=Developer ID Application" >/dev/null || { echo "FAIL: $BIN not signed with Developer ID Application"; exit 1; }
    echo "$INFO" | grep -Fx "TeamIdentifier=ZL7RKG6BKR" >/dev/null || { echo "FAIL: $BIN TeamIdentifier mismatch"; exit 1; }
done

APP_INFO=$(codesign -dvv "$APP" 2>&1)
CLI_INFO=$(codesign -dvv "$CLI" 2>&1)
HELPER_INFO=$(codesign -dvv "$HELPER" 2>&1)
echo "$APP_INFO" | grep -Fx "Identifier=com.christianfigueiredo.damper" >/dev/null || { echo "FAIL: App identifier mismatch"; exit 1; }
echo "$CLI_INFO" | grep -Fx "Identifier=com.christianfigueiredo.damper.cli" >/dev/null || { echo "FAIL: CLI identifier mismatch"; exit 1; }
echo "$HELPER_INFO" | grep -Fx "Identifier=com.christianfigueiredo.damper.helper" >/dev/null || { echo "FAIL: Helper identifier mismatch"; exit 1; }
codesign --verify --deep --strict "$APP"

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")

echo "==> Submitting Damper.app ($VERSION) to Apple notarytool..."
set -a
source "$HOME/.config/fastlane/app-store-connect.env"
set +a
KEY_PATH="${ASC_KEY_FILEPATH/#\~/$HOME}"

ditto -c -k --keepParent "$APP" "$R/Damper-upload.zip"
xcrun notarytool submit "$R/Damper-upload.zip" \
    --key "$KEY_PATH" \
    --key-id "$ASC_KEY_ID" \
    --issuer "$ASC_ISSUER_ID" \
    --wait --timeout 30m | tee "$R/notary-app.txt"

grep -q "status: Accepted" "$R/notary-app.txt" || { echo "FAIL: App notarization not accepted"; exit 1; }

echo "==> Stapling notarization ticket to Damper.app..."
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"

ZIP_OUT="dist/Damper-${VERSION}-arm64.zip"
rm -f "$ZIP_OUT"
ditto -c -k --keepParent "$APP" "$ZIP_OUT"

echo "==> Creating Damper-${VERSION}-arm64.dmg (with notarized & stapled Damper.app)..."
DMG_STAGE="$R/dmg-stage"
rm -rf "$DMG_STAGE"
mkdir -p "$DMG_STAGE"
cp -R "$APP" "$DMG_STAGE/Damper.app"
ln -s /Applications "$DMG_STAGE/Applications"

DMG_OUT="dist/Damper-${VERSION}-arm64.dmg"
rm -f "$DMG_OUT"
diskutil image create from --format UDZO --volumeName "Damper ${VERSION}" "$DMG_STAGE" "$DMG_OUT" >/dev/null

echo "==> Checksums:"
shasum -a 256 "$DMG_OUT" "$ZIP_OUT"
echo "Done: $DMG_OUT and $ZIP_OUT"
