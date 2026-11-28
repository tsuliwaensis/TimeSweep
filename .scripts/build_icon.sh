#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
RESOURCE_DIR="${1:?Usage: build_icon.sh resource-directory [work-directory]}"
if [ -n "${2:-}" ]; then
    ICON_WORK_DIR="$2"
else
    ICON_WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/timesweep-icon.XXXXXX")"
    trap 'rm -rf "$ICON_WORK_DIR"' EXIT
fi
mkdir -p "$RESOURCE_DIR" "$ICON_WORK_DIR"

# Keep ictool's input and output in its work directory, without source quarantine metadata.
STAGED_ICON_DIR="$(mktemp -d "$ICON_WORK_DIR/source.XXXXXX")"
if [ -n "${2:-}" ]; then
    trap 'rm -rf "$STAGED_ICON_DIR"' EXIT
fi
cp -RX "$PROJECT_DIR/TimeSweep.icon" "$STAGED_ICON_DIR/"
mkdir -p "$STAGED_ICON_DIR/Resources"

xcrun actool "$STAGED_ICON_DIR/TimeSweep.icon" \
  --compile "$STAGED_ICON_DIR/Resources" \
  --platform macosx \
  --minimum-deployment-target "${MACOSX_DEPLOYMENT_TARGET:-14.4}" \
  --app-icon TimeSweep \
  --target-device mac \
  --output-partial-info-plist "$ICON_WORK_DIR/icon-info.plist" \
  --output-format human-readable-text

cp -R "$STAGED_ICON_DIR/Resources/." "$RESOURCE_DIR/"
