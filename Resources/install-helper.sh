#!/bin/bash
set -euo pipefail

export PATH="/usr/bin:/bin:/usr/sbin:/sbin"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SRC_HELPER="${SCRIPT_DIR}/keepawake-helper.sh"

SUPPORT_DIR="/Library/Application Support/KeepAwake"
DEST_HELPER="${SUPPORT_DIR}/keepawake-helper"
SUDOERS_FILE="/etc/sudoers.d/com_orca_keepawake"
LAUNCHD_PLIST="/Library/LaunchDaemons/com.orca.keepawake.bootreset.plist"

if [ "$(/usr/bin/id -u)" -ne 0 ]; then
    echo "Must run as root" >&2
    exit 1
fi

if [ ! -f "$SRC_HELPER" ]; then
    echo "Missing helper source: $SRC_HELPER" >&2
    exit 1
fi

/bin/mkdir -p "$SUPPORT_DIR"
/usr/sbin/chown root:wheel "$SUPPORT_DIR"
/bin/chmod 0755 "$SUPPORT_DIR"

/bin/cp -f "$SRC_HELPER" "${DEST_HELPER}.tmp"
/usr/sbin/chown root:wheel "${DEST_HELPER}.tmp"
/bin/chmod 0755 "${DEST_HELPER}.tmp"
/bin/mv -f "${DEST_HELPER}.tmp" "$DEST_HELPER"

/bin/mkdir -p /etc/sudoers.d
TMP_SUDOERS="$(/usr/bin/mktemp /tmp/keepawake_sudoers.XXXXXX)"
trap '/bin/rm -f "$TMP_SUDOERS"' EXIT

cat > "$TMP_SUDOERS" <<'EOF'
# Managed by KeepAwake.app - enables passwordless clamshell sleep toggle & safety watchdog
Defaults!/Library/Application\ Support/KeepAwake/keepawake-helper !requiretty
%admin ALL=(root) NOPASSWD: /Library/Application\ Support/KeepAwake/keepawake-helper
EOF

/usr/sbin/chown root:wheel "$TMP_SUDOERS"
/bin/chmod 0440 "$TMP_SUDOERS"
/usr/sbin/visudo -cf "$TMP_SUDOERS" >/dev/null
/bin/mv -f "$TMP_SUDOERS" "$SUDOERS_FILE"

cat > "${LAUNCHD_PLIST}.tmp" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.orca.keepawake.bootreset</string>
    <key>ProgramArguments</key>
    <array>
        <string>/Library/Application Support/KeepAwake/keepawake-helper</string>
        <string>boot-cleanup</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
</dict>
</plist>
EOF

/usr/sbin/chown root:wheel "${LAUNCHD_PLIST}.tmp"
/bin/chmod 0644 "${LAUNCHD_PLIST}.tmp"
/bin/mv -f "${LAUNCHD_PLIST}.tmp" "$LAUNCHD_PLIST"

echo "KeepAwake privileged helper installed successfully."
