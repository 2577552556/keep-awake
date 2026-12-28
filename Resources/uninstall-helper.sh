#!/bin/bash
set -euo pipefail

export PATH="/usr/bin:/bin:/usr/sbin:/sbin"

SUPPORT_DIR="/Library/Application Support/KeepAwake"
DEST_HELPER="${SUPPORT_DIR}/keepawake-helper"
SUDOERS_FILE="/etc/sudoers.d/com_orca_keepawake"
LAUNCHD_PLIST="/Library/LaunchDaemons/com.orca.keepawake.bootreset.plist"

if [ "$(/usr/bin/id -u)" -ne 0 ]; then
    echo "Must run as root" >&2
    exit 1
fi

if [ -x "$DEST_HELPER" ]; then
    "$DEST_HELPER" stop 0 >/dev/null 2>&1 || true
fi

/usr/bin/pmset -a disablesleep 0 >/dev/null 2>&1 || true
/bin/rm -f "$SUDOERS_FILE" "$LAUNCHD_PLIST" /var/run/keepawake-session.env /var/run/keepawake-watchdog.pid
/bin/rm -rf "$SUPPORT_DIR"

echo "KeepAwake privileged helper uninstalled."
