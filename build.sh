#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
INSTALL_DIR="${INSTALL_DIR:-/Applications/KeepAwake.app}"
CLI_LINK_DIR="${HOME}/.local/bin"
ARCH="$(uname -m)"

echo "==> Preparing bundle directory: $INSTALL_DIR"
mkdir -p \
  "$INSTALL_DIR/Contents/MacOS" \
  "$INSTALL_DIR/Contents/Resources" \
  "$INSTALL_DIR/Contents/Library/LaunchDaemons"

# Remove obsolete legacy scripts if upgrading from v1.0.0
rm -f \
  "$INSTALL_DIR/Contents/Resources/keepawake-helper.sh" \
  "$INSTALL_DIR/Contents/Resources/install-helper.sh" \
  "$INSTALL_DIR/Contents/Resources/uninstall-helper.sh"

echo "==> Compiling KeepAwakeDaemon (Swift native ${ARCH})..."
swiftc -O -swift-version 5 \
  -target "${ARCH}-apple-macos13.0" \
  -framework Foundation \
  -framework IOKit \
  "$SCRIPT_DIR/Sources/PowerMonitor.swift" \
  "$SCRIPT_DIR/Sources/KeepAwakeDaemon.swift" \
  -o "$INSTALL_DIR/Contents/MacOS/KeepAwakeDaemon"

echo "==> Compiling KeepAwake GUI & CLI (Swift native ${ARCH})..."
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

echo "==> Copying Info.plist and SMAppService LaunchDaemon plist..."
cp -f "$SCRIPT_DIR/Info.plist" "$INSTALL_DIR/Contents/Info.plist"
cp -f \
  "$SCRIPT_DIR/Resources/com.orca.keepawake.daemon.plist" \
  "$INSTALL_DIR/Contents/Library/LaunchDaemons/com.orca.keepawake.daemon.plist"
chmod 0644 "$INSTALL_DIR/Contents/Library/LaunchDaemons/com.orca.keepawake.daemon.plist"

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

echo "==> Signing nested helper daemon and outer app bundle..."
codesign --force --sign - -i com.orca.keepawake.daemon "$INSTALL_DIR/Contents/MacOS/KeepAwakeDaemon"
codesign --force --sign - -i com.orca.keepawake "$INSTALL_DIR"

# Register with LaunchServices so System Settings -> Login Items displays display name & icon immediately
LSREG="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [ -x "$LSREG" ]; then
  "$LSREG" -f "$INSTALL_DIR" >/dev/null 2>&1 || true
fi

# Seamlessly reload running daemon if already approved and active
if [ -S "/var/run/com.orca.keepawake.sock" ]; then
  python3 -c '
import socket
try:
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.settimeout(1.0)
    s.connect("/var/run/com.orca.keepawake.sock")
    s.sendall(b"RESTART\n")
    s.recv(64)
    s.close()
except Exception:
    pass
' >/dev/null 2>&1 || true
fi

mkdir -p "$CLI_LINK_DIR"
ln -sf "$INSTALL_DIR/Contents/MacOS/KeepAwake" "$CLI_LINK_DIR/keepawake"

echo "==> Done!"
echo "    App Bundle: $INSTALL_DIR"
echo "    CLI Link:   $CLI_LINK_DIR/keepawake"
