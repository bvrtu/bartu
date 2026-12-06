#!/bin/bash
# Builds Bartu.app WITHOUT Xcode, using SwiftPM from the Command
# Line Tools. Useful when Xcode isn't set up (e.g. license not accepted yet).
# The Xcode project (Bartu.xcodeproj) is the primary build path.
#
#   scripts/build-app.sh [debug|release]
#
# Output: build/<config>/Bartu.app
#
# Signing: uses the first "Apple Development" identity in the keychain so the
# Accessibility permission survives rebuilds (TCC remembers the signing
# identity). Override with SIGN_IDENTITY="..." or SIGN_IDENTITY="-" (ad-hoc;
# macOS will then forget the Accessibility grant after every rebuild).
set -euo pipefail

CONFIG="${1:-debug}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Bartu"
BUNDLE_ID="com.bartuerdem.Bartu"
VERSION="1.0.0"
BUILD_NUMBER="1"
MIN_MACOS="15.0"

# Use Xcode's toolchain if usable, otherwise the Command Line Tools.
if ! xcrun --find swift >/dev/null 2>&1 && [ -d /Library/Developer/CommandLineTools ]; then
    export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi

cd "$ROOT"
echo "▸ swift build -c $CONFIG"
swift build -c "$CONFIG" --product "$APP_NAME"
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"

APP="$ROOT/build/$CONFIG/$APP_NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/$APP_NAME" "$APP/Contents/MacOS/$APP_NAME"

# System-wide Now Playing adapter (BSD-3), embedded exactly like the Xcode
# build: framework in Contents/Frameworks (not linked), script + license in
# Resources.
ADAPTER="$ROOT/Vendor/MediaRemoteAdapter"
mkdir -p "$APP/Contents/Frameworks"
cp -R "$ADAPTER/MediaRemoteAdapter.framework" "$APP/Contents/Frameworks/"
cp "$ADAPTER/mediaremote-adapter.pl" "$ADAPTER/LICENSE" "$APP/Contents/Resources/"
cp "$ROOT/Helpers/media-stream-guard.pl" "$APP/Contents/Resources/"

# Info.plist: substitute the Xcode build-setting placeholders.
sed -e "s/\$(PRODUCT_NAME)/$APP_NAME/g" \
    -e "s/\$(EXECUTABLE_NAME)/$APP_NAME/g" \
    -e "s/\$(PRODUCT_BUNDLE_IDENTIFIER)/$BUNDLE_ID/g" \
    -e "s/\$(MARKETING_VERSION)/$VERSION/g" \
    -e "s/\$(CURRENT_PROJECT_VERSION)/$BUILD_NUMBER/g" \
    -e "s/\$(MACOSX_DEPLOYMENT_TARGET)/$MIN_MACOS/g" \
    "$ROOT/Bartu/Info.plist" > "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" >/dev/null

# Icon: build an .icns from the asset catalog PNGs (actool needs full Xcode).
ICONSET_SRC="$ROOT/Bartu/Assets.xcassets/AppIcon.appiconset"
if [ -f "$ICONSET_SRC/icon_1024.png" ]; then
    ICONSET="$(mktemp -d)/AppIcon.iconset"
    mkdir -p "$ICONSET"
    for size in 16 32 128 256 512; do
        cp "$ICONSET_SRC/icon_${size}.png" "$ICONSET/icon_${size}x${size}.png"
        cp "$ICONSET_SRC/icon_$((size * 2)).png" "$ICONSET/icon_${size}x${size}@2x.png"
    done
    iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
fi

# Sign.
IDENTITY="${SIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
    IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | grep -m1 'Apple Development' | sed -E 's/.*"(.*)"/\1/' || true)"
fi
IDENTITY="${IDENTITY:--}"
echo "▸ codesign with: $IDENTITY"
# Nested code first, then the app.
codesign --force --options runtime --timestamp=none --sign "$IDENTITY" \
    "$APP/Contents/Frameworks/MediaRemoteAdapter.framework"
codesign --force --options runtime --timestamp=none \
    --entitlements "$ROOT/Bartu/Bartu.entitlements" \
    --sign "$IDENTITY" "$APP"
codesign --verify --deep --strict "$APP"

echo "✓ Built $APP"
