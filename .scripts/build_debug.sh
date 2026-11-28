#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SRC_DIR="$PROJECT_DIR/TimeSweep"
APP_NAME="TimeSweep"
BINARY_NAME="TimeSweep"
BUILD_DIR="$PROJECT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
BINARY_PATH="$APP_BUNDLE/Contents/MacOS/$BINARY_NAME"
MANIFEST="$BUILD_DIR/.source_manifest"
ENTITLEMENTS="$SRC_DIR/$BINARY_NAME.entitlements"

# Pick signing identity: Apple Development cert > ad-hoc
SIGN_IDENTITY="-"
APPLE_DEV_CERT=$(security find-identity -v -p codesigning 2>/dev/null | grep "Apple Development" | head -1 | sed 's/.*"\(.*\)"/\1/' || true)
if [ -n "$APPLE_DEV_CERT" ]; then
    SIGN_IDENTITY="$APPLE_DEV_CERT"
    echo "==> Signing identity: $SIGN_IDENTITY"
fi

# Compute collective source checksum
CURRENT_HASH="$(find "$SRC_DIR" -name "*.swift" -exec md5 -r {} + | sort | md5 -r | cut -d' ' -f1)"

# Check if any source changed
NEEDS_BUILD=true
if [ -f "$BINARY_PATH" ] && [ -f "$MANIFEST" ]; then
    OLD_HASH="$(cat "$MANIFEST")"
    if [ "$OLD_HASH" = "$CURRENT_HASH" ]; then
        NEEDS_BUILD=false
        echo "✅ No source changes — using existing binary."
    fi
fi

if $NEEDS_BUILD; then
    echo "==> Compiling Swift sources (DEBUG)..."
    TEMP_BINARY=$(mktemp /tmp/"$BINARY_NAME".XXXXXX)
    find "$SRC_DIR" -name "*.swift" -print0 | xargs -0 swiftc \
      -target arm64-apple-macosx14.4 \
      -sdk "$(xcrun --show-sdk-path)" \
      -o "$TEMP_BINARY" \
      -module-name "$BINARY_NAME" \
      -emit-executable \
      -g

    mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
    cp "$TEMP_BINARY" "$BINARY_PATH"
    rm -f "$TEMP_BINARY"

    echo "APPL????" > "$APP_BUNDLE/Contents/PkgInfo"

    echo "==> Build complete."
fi

/bin/bash "$PROJECT_DIR/.scripts/build_icon.sh" "$APP_BUNDLE/Contents/Resources"
cp "$PROJECT_DIR/LICENSE" "$APP_BUNDLE/Contents/Resources/LICENSE"
/bin/bash "$PROJECT_DIR/.scripts/build_helper.sh" "$APP_BUNDLE"

echo "==> Resolving Info.plist from Xcode Debug settings..."
python3 "$PROJECT_DIR/.scripts/write_info_plist.py" Debug "$APP_BUNDLE/Contents/Info.plist"

MARKETING_VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP_BUNDLE/Contents/Info.plist")"
CURRENT_PROJECT_VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$APP_BUNDLE/Contents/Info.plist")"
export MARKETING_VERSION CURRENT_PROJECT_VERSION

CONFIGURATION="Debug" SIGN_IDENTITY="$SIGN_IDENTITY" \
  /bin/bash "$PROJECT_DIR/.scripts/build_notification_app.sh" "$APP_BUNDLE"

# Always re-sign (cached binary may have stale/adhoc signature)
echo "==> Code-signing with hardened runtime (identity: $SIGN_IDENTITY)..."
codesign --force --options runtime --sign "$SIGN_IDENTITY" --entitlements "$ENTITLEMENTS" "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE/Contents/Helpers/TimeSweep Notifications.app"
codesign --verify --deep --strict "$APP_BUNDLE"
codesign -dv "$APP_BUNDLE" 2>&1 | grep -E "Signature|Signed|adhoc|TeamIdentifier"

if $NEEDS_BUILD; then
    echo "$CURRENT_HASH" > "$MANIFEST"
    echo "✅ Build & sign complete."
fi

echo ""
echo "App: $BINARY_PATH"
