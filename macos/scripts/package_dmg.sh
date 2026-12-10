#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/TwoWay.app"
DMG_PATH="$DIST_DIR/TwoWay-v1.0.dmg"

rm -rf "$DIST_DIR"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

cd "$ROOT_DIR"
swift build -c release
cp "$ROOT_DIR/.build/release/TwoWayMac" "$APP_BUNDLE/Contents/MacOS/TwoWayMac"
cp "$ROOT_DIR/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"

BUILD_EPOCH_MS="$(date +%s)000"
cat > "$APP_BUNDLE/Contents/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>com.twoway.mac</string>
    <key>CFBundleName</key>
    <string>TwoWay</string>
    <key>CFBundleExecutable</key>
    <string>TwoWayMac</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSLocalNetworkUsageDescription</key>
    <string>TwoWay connects directly to your Android phone over local Wi-Fi for notifications, clipboard sync, and file transfers.</string>
    <key>NSBonjourServices</key>
    <array>
        <string>_twoway._tcp</string>
    </array>
    <key>TwoWayBuildEpochMs</key>
    <string>${BUILD_EPOCH_MS}</string>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key>
            <string>Any File or Folder</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>public.item</string>
                <string>public.folder</string>
            </array>
        </dict>
    </array>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key>
            <string>com.twoway.mac.url</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>twoway</string>
            </array>
        </dict>
    </array>
    <key>NSServices</key>
    <array>
        <dict>
            <key>NSMenuItem</key>
            <dict>
                <key>default</key>
                <string>Send to Phone with TwoWay</string>
            </dict>
            <key>NSMessage</key>
            <string>sendToPhoneService</string>
            <key>NSPortName</key>
            <string>TwoWay</string>
            <key>NSSendFileTypes</key>
            <array>
                <string>public.item</string>
                <string>public.folder</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
EOF

if [[ -n "${DEVELOPER_ID:-}" ]]; then
    codesign --force --deep --options runtime --sign "$DEVELOPER_ID" "$APP_BUNDLE"
else
    codesign --force --deep --sign - "$APP_BUNDLE"
fi

hdiutil create -volname "TwoWay" -srcfolder "$APP_BUNDLE" -ov -format UDZO "$DMG_PATH"

if [[ -n "${DEVELOPER_ID:-}" && -n "${APPLE_ID:-}" && -n "${APPLE_TEAM_ID:-}" && -n "${APPLE_APP_PASSWORD:-}" ]]; then
    codesign --force --sign "$DEVELOPER_ID" "$DMG_PATH"
    xcrun notarytool submit "$DMG_PATH" --apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" --password "$APPLE_APP_PASSWORD" --wait
    xcrun stapler staple "$DMG_PATH"
fi

echo "Created $DMG_PATH"
