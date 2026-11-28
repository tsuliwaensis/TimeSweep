#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TEST_RUNNER="$PROJECT_DIR/build/TimeSweep-tests"
CLI_TOOL="/tmp/TimeSweep-helper-cli"

ENTRY_DIR=$(mktemp -d "${TMPDIR:-/tmp}/timesweep-tests.XXXXXX")
trap 'rm -rf "$ENTRY_DIR"' EXIT
ENTRY_FILE="$ENTRY_DIR/main.swift"
printf 'import Foundation\nCLI.main()\n' > "$ENTRY_FILE"

echo "==> Building CLI tool..."
swiftc \
  "$ENTRY_FILE" \
  "$PROJECT_DIR/PrivilegedHelper/CLI.swift" \
  "$PROJECT_DIR/TimeSweep/Services/HelperProtocol.swift" \
  -o "$CLI_TOOL" \
  -target arm64-apple-macosx14.4 \
  -sdk "$(xcrun --show-sdk-path)" \
  -emit-executable \
  -O

echo "==> Compiling test sources..."
find "$PROJECT_DIR/Tests" -name "*.swift" -print0 | xargs -0 swiftc \
  -target arm64-apple-macosx14.4 \
  -sdk "$(xcrun --show-sdk-path)" \
  "$PROJECT_DIR/TimeSweep/Services/AppCommand.swift" \
  "$PROJECT_DIR/TimeSweep/Services/MainMenuPolicy.swift" \
  "$PROJECT_DIR/TimeSweep/Views/NativeToolTip.swift" \
  "$PROJECT_DIR/TimeSweep/Models/NotificationDelivery.swift" \
  "$PROJECT_DIR/TimeSweep/Models/TrimSchedule.swift" \
  "$PROJECT_DIR/TimeSweep/Services/ScheduleAuthorization.swift" \
  "$PROJECT_DIR/PrivilegedHelper/HelperDaemon.swift" \
  "$PROJECT_DIR/TimeSweep/Services/HelperProtocol.swift" \
  "$PROJECT_DIR/PrivilegedHelper/HelperCommand.swift" \
  "$PROJECT_DIR/PrivilegedHelper/NotificationLauncher.swift" \
  "$PROJECT_DIR/PrivilegedHelper/ScheduledBackupOperations.swift" \
  "$PROJECT_DIR/PrivilegedHelper/SchedulerStore.swift" \
  "$PROJECT_DIR/PrivilegedHelper/TrimScheduler.swift" \
  -o "$TEST_RUNNER" \
  -emit-executable \
  -O

echo ""
echo "==> Running tests..."
"$TEST_RUNNER"
