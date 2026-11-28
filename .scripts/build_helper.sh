#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_BUNDLE="${1:?Usage: build_helper.sh app-bundle [work-directory]}"
HELPER_SOURCE_DIR="$PROJECT_DIR/PrivilegedHelper"
HELPER_OUTPUT_DIR="$APP_BUNDLE/Contents/Library/LaunchServices"
HELPER_PLIST="com.rhpt.TimeSweep.helper.plist"
HELPER_SDK="$(xcrun --sdk macosx --show-sdk-path)"
HELPER_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-14.4}"

if [ -n "${2:-}" ]; then
    HELPER_WORK_DIR="$2"
else
    HELPER_WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/timesweep-helper.XXXXXX")"
    trap 'rm -rf "$HELPER_WORK_DIR"' EXIT
fi

HELPER_BINARY="$HELPER_WORK_DIR/TimeSweep AutoTrim Executor"
mkdir -p "$HELPER_OUTPUT_DIR" "$HELPER_WORK_DIR/ModuleCache"
read -r -a HELPER_ARCHITECTURES <<< "${ARCHS:-arm64}"
HELPER_SLICES=()

for HELPER_ARCH in "${HELPER_ARCHITECTURES[@]}"; do
    echo "==> Compiling privileged helper ($HELPER_ARCH)..."
    HELPER_SLICE="$HELPER_WORK_DIR/TimeSweep AutoTrim Executor-$HELPER_ARCH"
    xcrun --sdk macosx swiftc \
      -target "$HELPER_ARCH-apple-macosx$HELPER_DEPLOYMENT_TARGET" \
      -sdk "$HELPER_SDK" \
      -module-cache-path "$HELPER_WORK_DIR/ModuleCache" \
      "$HELPER_SOURCE_DIR/main.swift" \
      "$HELPER_SOURCE_DIR/HelperDaemon.swift" \
      "$HELPER_SOURCE_DIR/HelperCommand.swift" \
      "$HELPER_SOURCE_DIR/NotificationLauncher.swift" \
      "$HELPER_SOURCE_DIR/ScheduledBackupOperations.swift" \
      "$HELPER_SOURCE_DIR/SchedulerStore.swift" \
      "$HELPER_SOURCE_DIR/TrimScheduler.swift" \
      "$PROJECT_DIR/TimeSweep/Models/NotificationDelivery.swift" \
      "$PROJECT_DIR/TimeSweep/Models/TrimSchedule.swift" \
      "$PROJECT_DIR/TimeSweep/Services/ScheduleAuthorization.swift" \
      "$PROJECT_DIR/TimeSweep/Services/HelperProtocol.swift" \
      -o "$HELPER_SLICE" \
      -module-name TimeSweepHelper \
      -emit-executable \
      -O
    HELPER_SLICES+=("$HELPER_SLICE")
done

if [ "${#HELPER_SLICES[@]}" -eq 1 ]; then
    cp "${HELPER_SLICES[0]}" "$HELPER_BINARY"
else
    xcrun lipo -create "${HELPER_SLICES[@]}" -output "$HELPER_BINARY"
fi

chmod 755 "$HELPER_BINARY"
codesign --force --options runtime --sign - "$HELPER_BINARY"
codesign --verify --strict "$HELPER_BINARY"
cp "$HELPER_BINARY" "$HELPER_OUTPUT_DIR/TimeSweep AutoTrim Executor"
cp "$HELPER_SOURCE_DIR/$HELPER_PLIST" "$HELPER_OUTPUT_DIR/$HELPER_PLIST"
rm -f "$HELPER_OUTPUT_DIR/TimeSweep-helper"
echo "==> Bundled privileged helper and launchd plist."
