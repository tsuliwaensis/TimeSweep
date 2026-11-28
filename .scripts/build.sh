#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SRC_DIR="$PROJECT_DIR/TimeSweep"
APP_NAME="TimeSweep"
BINARY_NAME="TimeSweep"
BUILD_DIR="$PROJECT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
NOTIFIER_BUNDLE="$APP_BUNDLE/Contents/Helpers/TimeSweep Notifications.app"

echo "==> Cleaning build directory..."
rm -rf "$BUILD_DIR"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

echo "==> Compiling Swift sources..."
find "$SRC_DIR" -name "*.swift" -print0 | xargs -0 swiftc \
  -target arm64-apple-macosx14.4 \
  -sdk "$(xcrun --show-sdk-path)" \
  -o "$APP_BUNDLE/Contents/MacOS/$BINARY_NAME" \
  -module-name "$BINARY_NAME" \
  -emit-executable \
  -O

/bin/bash "$PROJECT_DIR/.scripts/build_icon.sh" "$APP_BUNDLE/Contents/Resources"
cp "$PROJECT_DIR/LICENSE" "$APP_BUNDLE/Contents/Resources/LICENSE"

echo "==> Resolving Info.plist from Xcode Release settings..."
python3 "$PROJECT_DIR/.scripts/write_info_plist.py" Release "$APP_BUNDLE/Contents/Info.plist"

MARKETING_VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP_BUNDLE/Contents/Info.plist")"
CURRENT_PROJECT_VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$APP_BUNDLE/Contents/Info.plist")"
export MARKETING_VERSION CURRENT_PROJECT_VERSION

/bin/bash "$PROJECT_DIR/.scripts/build_helper.sh" "$APP_BUNDLE"
CONFIGURATION="Release" SIGN_IDENTITY="-" /bin/bash "$PROJECT_DIR/.scripts/build_notification_app.sh" "$APP_BUNDLE"

echo "==> Creating PkgInfo..."
echo "APPL????" > "$APP_BUNDLE/Contents/PkgInfo"

echo "==> Code-signing app with hardened runtime (ad-hoc)..."
codesign --force --options runtime --sign - --entitlements "$SRC_DIR/$BINARY_NAME.entitlements" "$APP_BUNDLE"
codesign --verify --deep --strict "$NOTIFIER_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"

echo ""
echo "✅ Build complete: $APP_BUNDLE"
echo ""
echo "To run: open \"$APP_BUNDLE\""
