#!/bin/zsh
# Builds and signs Damper.app (bundles `damper` CLI in Contents/Helpers/damper and optional
# SMAppService privileged helper in Contents/Library/LaunchServices + LaunchDaemons).
# Usage:
#   ./scripts/make-app.sh --check     Builds build/Damper Check.app (isolated ID for screenshots)
#   ./scripts/make-app.sh --install   Builds, signs, installs /Applications/Damper.app + ~/.local/bin/damper
set -euo pipefail
cd "${0:A:h}/.."

CHECK=0
INSTALL=0
for arg in "$@"; do
    case "$arg" in
        --check) CHECK=1 ;;
        --install) INSTALL=1 ;;
    esac
done

# SwiftPM stamps the binary with the deployment target as its SDK, and macOS then gives the window its
# older controls. Say which SDK it was really built with.
SDK=(-Xlinker -platform_version -Xlinker macos -Xlinker 15.0 -Xlinker "$(xcrun --show-sdk-version)")
swift build -c release --product DamperApp "${SDK[@]}"
swift build -c release --product damper "${SDK[@]}"
if (( ! CHECK )); then
    swift build -c release --product damper-helper "${SDK[@]}"
fi

if (( CHECK )); then
    NAME="Damper Check"
    ID="com.christianfigueiredo.damper.check"
else
    NAME="Damper"
    ID="com.christianfigueiredo.damper"
fi

STAGE="build/$NAME.app"
rm -rf "$STAGE"
mkdir -p "$STAGE/Contents/MacOS" "$STAGE/Contents/Helpers" "$STAGE/Contents/Resources"

cp .build/release/DamperApp "$STAGE/Contents/MacOS/Damper"
cp .build/release/damper "$STAGE/Contents/Helpers/damper"
# The icon: an Icon Composer file, compiled into Assets.car with an AppIcon.icns for older systems.
xcrun actool Resources/AppIcon.icon --compile "$STAGE/Contents/Resources" --platform macosx \
    --minimum-deployment-target 15.0 --app-icon AppIcon \
    --output-partial-info-plist "$(mktemp -t damper-icon)" >/dev/null

if (( ! CHECK )); then
    mkdir -p "$STAGE/Contents/Library/LaunchServices" "$STAGE/Contents/Library/LaunchDaemons"
    cp .build/release/damper-helper "$STAGE/Contents/Library/LaunchServices/com.christianfigueiredo.damper.helper"

    cat > "$STAGE/Contents/Library/LaunchDaemons/com.christianfigueiredo.damper.helper.plist" <<DAEMONPL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.christianfigueiredo.damper.helper</string>
    <key>BundleProgram</key>
    <string>Contents/Library/LaunchServices/com.christianfigueiredo.damper.helper</string>
    <key>MachServices</key>
    <dict>
        <key>com.christianfigueiredo.damper.helper</key>
        <true/>
    </dict>
    <key>AssociatedBundleIdentifiers</key>
    <array>
        <string>com.christianfigueiredo.damper</string>
    </array>
</dict>
</plist>
DAEMONPL
fi

cat > "$STAGE/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$ID</string>
<key>CFBundleName</key><string>$NAME</string>
<key>CFBundleDisplayName</key><string>$NAME</string>
<key>CFBundleExecutable</key><string>Damper</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleIconName</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>11</string>
<key>CFBundleShortVersionString</key><string>0.6.3</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PL

SIGN=$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ {print $2; exit}')
SIGN_ID="${SIGN:--}"

# Sign inside-out so helper and CLI carry explicit bundle identifiers matching the XPC code-signing requirement.
codesign --force --options runtime --identifier "com.christianfigueiredo.damper.cli" --sign "$SIGN_ID" "$STAGE/Contents/Helpers/damper"
if (( ! CHECK )); then
    codesign --force --options runtime --identifier "com.christianfigueiredo.damper.helper" --sign "$SIGN_ID" "$STAGE/Contents/Library/LaunchServices/com.christianfigueiredo.damper.helper"
fi
codesign --force --options runtime --sign "$SIGN_ID" "$STAGE"
codesign --verify --deep --strict "$STAGE"

if (( INSTALL )) && (( ! CHECK )); then
    # Quit existing running Damper cleanly so paused processes resume before replacing the binary.
    osascript -e 'tell application id "com.christianfigueiredo.damper" to quit' >/dev/null 2>&1 || true
    sleep 0.4
    rm -rf "/Applications/Damper.app"
    # Move (never leave a stray bundle with the real bundle ID outside /Applications).
    mv "$STAGE" "/Applications/Damper.app"
    mkdir -p "$HOME/.local/bin"
    ln -sf "/Applications/Damper.app/Contents/Helpers/damper" "$HOME/.local/bin/damper"
    echo "Installed /Applications/Damper.app (v0.6.3) and linked ~/.local/bin/damper"
else
    echo "Built $STAGE"
fi
