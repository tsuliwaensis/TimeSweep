#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_BUNDLE="${1:?Usage: build_notification_app.sh app-bundle [work-directory]}"
NOTIFIER_SOURCE_DIR="$PROJECT_DIR/NotificationApp"
NOTIFIER_APP_NAME="TimeSweep Notifications.app"
NOTIFIER_BINARY_NAME="TimeSweepNotifications"
NOTIFIER_OUTPUT_BUNDLE="$APP_BUNDLE/Contents/Helpers/$NOTIFIER_APP_NAME"
NOTIFIER_SDK="$(xcrun --sdk macosx --show-sdk-path)"
NOTIFIER_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-14.4}"
NOTIFIER_MARKETING_VERSION="${MARKETING_VERSION:-2.2}"
NOTIFIER_BUILD_VERSION="${CURRENT_PROJECT_VERSION:-1791592147}"

if [ -n "${SIGN_IDENTITY:-}" ]; then
    RESOLVED_SIGN_IDENTITY="$SIGN_IDENTITY"
elif [ -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" ]; then
    RESOLVED_SIGN_IDENTITY="$EXPANDED_CODE_SIGN_IDENTITY"
else
    RESOLVED_SIGN_IDENTITY="-"
fi

if [ "${CONFIGURATION:-Release}" = "Debug" ]; then
    SWIFT_OPT_FLAGS=("-Onone" "-g")
else
    SWIFT_OPT_FLAGS=("-O")
fi

if [ -n "${2:-}" ]; then
    NOTIFIER_WORK_DIR="$2"
else
    NOTIFIER_WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/timesweep-notifier.XXXXXX")"
    trap 'rm -rf "$NOTIFIER_WORK_DIR"' EXIT
fi

NOTIFIER_BINARY="$NOTIFIER_WORK_DIR/$NOTIFIER_BINARY_NAME"
NOTIFIER_BUNDLE="$NOTIFIER_WORK_DIR/$NOTIFIER_APP_NAME"
rm -rf "$NOTIFIER_BUNDLE"
mkdir -p \
  "$NOTIFIER_BUNDLE/Contents/MacOS" \
  "$NOTIFIER_BUNDLE/Contents/Resources" \
  "$NOTIFIER_WORK_DIR/ModuleCache"

read -r -a NOTIFIER_ARCHITECTURES <<< "${ARCHS:-arm64}"
NOTIFIER_SLICES=()

for NOTIFIER_ARCH in "${NOTIFIER_ARCHITECTURES[@]}"; do
    echo "==> Compiling notification app ($NOTIFIER_ARCH)..."
    NOTIFIER_SLICE="$NOTIFIER_WORK_DIR/$NOTIFIER_BINARY_NAME-$NOTIFIER_ARCH"
    xcrun --sdk macosx swiftc \
      -target "$NOTIFIER_ARCH-apple-macosx$NOTIFIER_DEPLOYMENT_TARGET" \
      -sdk "$NOTIFIER_SDK" \
      -module-cache-path "$NOTIFIER_WORK_DIR/ModuleCache" \
      "$NOTIFIER_SOURCE_DIR/main.swift" \
      "$NOTIFIER_SOURCE_DIR/NotificationAppDelegate.swift" \
      "$NOTIFIER_SOURCE_DIR/NotificationClient.swift" \
      "$PROJECT_DIR/TimeSweep/Models/NotificationDelivery.swift" \
      "$PROJECT_DIR/TimeSweep/Models/TrimSchedule.swift" \
      "$PROJECT_DIR/TimeSweep/Services/HelperProtocol.swift" \
      -o "$NOTIFIER_SLICE" \
      -module-name "$NOTIFIER_BINARY_NAME" \
      -emit-executable \
      "${SWIFT_OPT_FLAGS[@]}"
    NOTIFIER_SLICES+=("$NOTIFIER_SLICE")
done

if [ "${#NOTIFIER_SLICES[@]}" -eq 1 ]; then
    cp "${NOTIFIER_SLICES[0]}" "$NOTIFIER_BINARY"
else
    xcrun lipo -create "${NOTIFIER_SLICES[@]}" -output "$NOTIFIER_BINARY"
fi

chmod 755 "$NOTIFIER_BINARY"
cp "$NOTIFIER_BINARY" "$NOTIFIER_BUNDLE/Contents/MacOS/$NOTIFIER_BINARY_NAME"
/bin/bash "$PROJECT_DIR/.scripts/build_icon.sh" \
  "$NOTIFIER_BUNDLE/Contents/Resources" "$NOTIFIER_WORK_DIR/Icon"
# Convert the supplied tone to 16-bit big-endian PCM AIFF for UNNotificationSound.
/usr/bin/afconvert -f AIFF -d BEI16 \
  "$NOTIFIER_SOURCE_DIR/Resources/Notification.m4r" \
  "$NOTIFIER_BUNDLE/Contents/Resources/TimeSweep-Notification.aiff"
echo "APPL????" > "$NOTIFIER_BUNDLE/Contents/PkgInfo"

sed \
  -e "s/\$(MARKETING_VERSION)/$NOTIFIER_MARKETING_VERSION/g" \
  -e "s/\$(CURRENT_PROJECT_VERSION)/$NOTIFIER_BUILD_VERSION/g" \
  -e "s/\$(MACOSX_DEPLOYMENT_TARGET)/$NOTIFIER_DEPLOYMENT_TARGET/g" \
  "$NOTIFIER_SOURCE_DIR/Info.plist" > "$NOTIFIER_BUNDLE/Contents/Info.plist"

plutil -lint "$NOTIFIER_BUNDLE/Contents/Info.plist" >/dev/null

echo "==> Code-signing notification app (identity: $RESOLVED_SIGN_IDENTITY)..."
codesign --force --options runtime --sign "$RESOLVED_SIGN_IDENTITY" "$NOTIFIER_BUNDLE"
codesign --verify --deep --strict "$NOTIFIER_BUNDLE"
mkdir -p "$NOTIFIER_OUTPUT_BUNDLE"
cp -R "$NOTIFIER_BUNDLE/." "$NOTIFIER_OUTPUT_BUNDLE/"
codesign --verify --deep --strict "$NOTIFIER_OUTPUT_BUNDLE"
echo "==> Bundled notification app: $NOTIFIER_OUTPUT_BUNDLE"
