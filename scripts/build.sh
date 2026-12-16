#!/usr/bin/env bash
# Builds a universal (arm64 + x86_64) dist/Tesseract.app, signs it, and zips it.
#
#   scripts/build.sh [--version X.Y.Z]
#
# Output:
#   dist/Tesseract.app
#   dist/Tesseract.zip            (stable name, for releases/latest/download/Tesseract.zip)
#   dist/Tesseract-<version>.zip
#
# Signing identity: $SIGN_IDENTITY, default "Tesseract Self-Signed" (see create-signing-cert.sh).
# Falls back to ad-hoc ("-") if that identity is not in the keychain.
set -euo pipefail

VERSION="0.2.0"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --version)
            [[ $# -ge 2 ]] || { echo "error: --version needs a value" >&2; exit 2; }
            VERSION="$2"; shift 2 ;;
        --version=*) VERSION="${1#*=}"; shift ;;
        -h|--help) sed -n '2,13p' "$0"; exit 0 ;;
        *) echo "error: unknown argument: $1" >&2; exit 2 ;;
    esac
done
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "error: version must look like X.Y.Z (got \"$VERSION\")" >&2
    exit 2
fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

APP_NAME="Tesseract"
BUNDLE_ID="io.github.soumen-developer.tesseract"
DIST="$ROOT/dist"
APP="$DIST/$APP_NAME.app"
BUILD_NUMBER="$(git rev-list --count HEAD 2>/dev/null || echo 1)"

echo "==> Building $APP_NAME $VERSION ($BUILD_NUMBER), universal release"
swift build -c release --arch arm64 --arch x86_64
# Older toolchains put universal products in .build/apple/Products/Release, newer ones in
# .build/out/Products/Release; ask SwiftPM, then fall back to the documented path.
BIN_DIR="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path 2>/dev/null || true)"
BINARY="$BIN_DIR/$APP_NAME"
[[ -x "$BINARY" ]] || BINARY="$ROOT/.build/apple/Products/Release/$APP_NAME"
[[ -x "$BINARY" ]] || { echo "error: built binary not found (tried $BIN_DIR and .build/apple)" >&2; exit 1; }

echo "==> Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BINARY" "$APP/Contents/MacOS/$APP_NAME"
cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

echo "==> Building the music helper"
"$ROOT/scripts/build-helper.sh" "$APP/Contents/Resources/MediaRemoteAdapter"

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>$APP_NAME</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>$APP_NAME</string>
    <key>CFBundleDisplayName</key>
    <string>$APP_NAME</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$BUILD_NUMBER</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.utilities</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSAppleEventsUsageDescription</key>
    <string>Tesseract uses this to play, pause and skip songs from the notch island.</string>
    <key>NSBluetoothAlwaysUsageDescription</key>
    <string>Tesseract uses this to show a pop-up when a Bluetooth device connects or disconnects.</string>
    <key>NSHumanReadableCopyright</key>
    <string>Copyright © 2026 the Tesseract contributors. GPL-3.0-only.</string>
</dict>
</plist>
EOF
plutil -lint "$APP/Contents/Info.plist" >/dev/null
printf 'APPL????' > "$APP/Contents/PkgInfo"

IDENTITY="${SIGN_IDENTITY:-Tesseract Self-Signed}"
# Captured before grepping: `security ... | grep -q` can die of SIGPIPE under pipefail.
IDENTITIES="$(security find-identity -p codesigning 2>/dev/null || true)"
if ! grep -qF "\"$IDENTITY\"" <<< "$IDENTITIES"; then
    echo "warning: signing identity \"$IDENTITY\" not found; signing ad-hoc." >&2
    echo "         Run scripts/create-signing-cert.sh for a stable identity." >&2
    IDENTITY="-"
fi
echo "==> Signing with \"$IDENTITY\""
codesign --force --options runtime --timestamp=none --entitlements "$ROOT/Resources/Tesseract.entitlements" --sign "$IDENTITY" "$APP"
codesign --verify --strict "$APP"

echo "==> Zipping"
rm -f "$DIST/$APP_NAME.zip" "$DIST/$APP_NAME-$VERSION.zip"
ditto -c -k --keepParent "$APP" "$DIST/$APP_NAME-$VERSION.zip"
cp "$DIST/$APP_NAME-$VERSION.zip" "$DIST/$APP_NAME.zip"

echo "==> Done"
echo "    $APP ($(lipo -archs "$APP/Contents/MacOS/$APP_NAME"))"
echo "    $DIST/$APP_NAME.zip"
echo "    $DIST/$APP_NAME-$VERSION.zip"
