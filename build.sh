#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
INSTALL_DIR="${INSTALL_DIR:-/Applications/KeepAwake.app}"
CLI_LINK_DIR="${HOME}/.local/bin"

echo "==> Preparing bundle directory: $INSTALL_DIR"
mkdir -p "$INSTALL_DIR/Contents/MacOS" "$INSTALL_DIR/Contents/Resources"

ARCH="$(uname -m)"
echo "==> Compiling KeepAwake (Swift native ${ARCH})..."
swiftc -O -swift-version 5 \
  -target "${ARCH}-apple-macos13.0" \
  -framework Cocoa \
  -framework SwiftUI \
  -framework IOKit \
  -framework ServiceManagement \
  -framework UserNotifications \
  "$SCRIPT_DIR/Sources/PowerMonitor.swift" \
  "$SCRIPT_DIR/Sources/HelperManager.swift" \
  "$SCRIPT_DIR/Sources/KeepAwakeEngine.swift" \
  "$SCRIPT_DIR/Sources/PopoverView.swift" \
  "$SCRIPT_DIR/Sources/main.swift" \
  -o "$INSTALL_DIR/Contents/MacOS/KeepAwake"

echo "==> Copying Info.plist and privileged helper scripts..."
cp -f "$SCRIPT_DIR/Info.plist" "$INSTALL_DIR/Contents/Info.plist"
cp -f "$SCRIPT_DIR/Resources/keepawake-helper.sh" "$INSTALL_DIR/Contents/Resources/keepawake-helper.sh"
cp -f "$SCRIPT_DIR/Resources/install-helper.sh" "$INSTALL_DIR/Contents/Resources/install-helper.sh"
cp -f "$SCRIPT_DIR/Resources/uninstall-helper.sh" "$INSTALL_DIR/Contents/Resources/uninstall-helper.sh"
chmod 0755 \
  "$INSTALL_DIR/Contents/Resources/keepawake-helper.sh" \
  "$INSTALL_DIR/Contents/Resources/install-helper.sh" \
  "$INSTALL_DIR/Contents/Resources/uninstall-helper.sh"

echo "==> Generating Retina AppIcon.icns..."
TMP_WORK="$(mktemp -d)"
trap 'rm -rf "$TMP_WORK"' EXIT
MASTER_PNG="$TMP_WORK/icon-1024.png"
ICONSET_DIR="$TMP_WORK/AppIcon.iconset"
mkdir -p "$ICONSET_DIR"

swift "$SCRIPT_DIR/Resources/generate-icon.swift" "$MASTER_PNG"

for sz in 16 32 128 256 512; do
  sips -z "$sz" "$sz" "$MASTER_PNG" --out "$ICONSET_DIR/icon_${sz}x${sz}.png" >/dev/null 2>&1
  dbl=$((sz * 2))
  sips -z "$dbl" "$dbl" "$MASTER_PNG" --out "$ICONSET_DIR/icon_${sz}x${sz}@2x.png" >/dev/null 2>&1
done
iconutil -c icns "$ICONSET_DIR" -o "$INSTALL_DIR/Contents/Resources/AppIcon.icns"

echo "==> Signing application bundle..."
codesign --force --deep --sign - "$INSTALL_DIR"

mkdir -p "$CLI_LINK_DIR"
ln -sf "$INSTALL_DIR/Contents/MacOS/KeepAwake" "$CLI_LINK_DIR/keepawake"

echo "==> Done!"
echo "    App Bundle: $INSTALL_DIR"
echo "    CLI Link:   $CLI_LINK_DIR/keepawake"
