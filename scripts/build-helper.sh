#!/usr/bin/env bash
# Builds the bundled music helper (vendored mediaremote-adapter, see ThirdParty/).
#
#   scripts/build-helper.sh <out-dir>
#
# Output in <out-dir>:
#   MediaRemoteAdapter.framework      universal (arm64 + x86_64), versioned A, signed
#   MediaRemoteAdapterTestClient      universal, signed
#   mediaremote-adapter.pl            the script that loads the framework
#
# Signing identity: $SIGN_IDENTITY, default "Tesseract Self-Signed"; ad-hoc if it is missing.
set -euo pipefail

[[ $# -eq 1 ]] || { echo "usage: scripts/build-helper.sh <out-dir>" >&2; exit 2; }

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="$ROOT/ThirdParty/mediaremote-adapter"
mkdir -p "$1"
OUT="$(cd "$1" && pwd)"
BUNDLE_ID="io.github.soumen-developer.tesseract.MediaRemoteAdapter"

FW="$OUT/MediaRemoteAdapter.framework"
rm -rf "$FW" "$OUT/MediaRemoteAdapterTestClient" "$OUT/mediaremote-adapter.pl"
mkdir -p "$FW/Versions/A/Resources"

cd "$SRC"
SOURCES=(
    src/adapter/env.m src/adapter/get.m src/adapter/globals.m src/adapter/keys.m
    src/adapter/now_playing.m src/adapter/repeat.m src/adapter/seek.m src/adapter/send.m
    src/adapter/shuffle.m src/adapter/speed.m src/adapter/stream.m src/adapter/commands.m
    src/adapter/test.m src/private/MediaRemote.m src/utility/Debounce.m src/utility/helpers.m
    src/adapter/parent_watch.m
)

echo "==> Building MediaRemoteAdapter.framework"
clang -arch x86_64 -arch arm64 -mmacosx-version-min=13.0 -fobjc-arc -fvisibility=default \
    -dynamiclib -I include -I src -I src/test "${SOURCES[@]}" \
    -framework Foundation -framework AppKit -framework UniformTypeIdentifiers \
    -install_name @rpath/MediaRemoteAdapter.framework/Versions/A/MediaRemoteAdapter \
    -o "$FW/Versions/A/MediaRemoteAdapter"

cat > "$FW/Versions/A/Resources/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>MediaRemoteAdapter</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>MediaRemoteAdapter</string>
    <key>CFBundlePackageType</key>
    <string>FMWK</string>
    <key>CFBundleShortVersionString</key>
    <string>0.9.1</string>
    <key>CFBundleVersion</key>
    <string>0.9.1</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
</dict>
</plist>
PLIST
plutil -lint "$FW/Versions/A/Resources/Info.plist" >/dev/null
ln -s A "$FW/Versions/Current"
ln -s Versions/Current/MediaRemoteAdapter "$FW/MediaRemoteAdapter"
ln -s Versions/Current/Resources "$FW/Resources"

echo "==> Building MediaRemoteAdapterTestClient"
# main.m has two harmless VLA warnings; show errors only.
clang -arch x86_64 -arch arm64 -mmacosx-version-min=13.0 -fobjc-arc -w -I src/test \
    src/test/main.m src/test/NowPlayingTest.m \
    -framework Foundation -framework MediaPlayer \
    -o "$OUT/MediaRemoteAdapterTestClient"

cp bin/mediaremote-adapter.pl "$OUT/mediaremote-adapter.pl"

IDENTITY="${SIGN_IDENTITY:-Tesseract Self-Signed}"
IDENTITIES="$(security find-identity -p codesigning 2>/dev/null || true)"
if ! grep -qF "\"$IDENTITY\"" <<< "$IDENTITIES"; then
    echo "warning: signing identity \"$IDENTITY\" not found; signing the helper ad-hoc." >&2
    IDENTITY="-"
fi
echo "==> Signing the helper with \"$IDENTITY\""
# "replacing existing signature" is the only chatter codesign adds here; keep real errors.
for target in "$FW" "$OUT/MediaRemoteAdapterTestClient"; do
    codesign --force --options runtime --timestamp=none --sign "$IDENTITY" "$target" \
        2> >(grep -v 'replacing existing signature' >&2)
done
codesign --verify --strict "$FW"
codesign --verify --strict "$OUT/MediaRemoteAdapterTestClient"
echo "==> Helper built in $OUT"
