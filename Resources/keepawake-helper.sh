#!/bin/bash
set -euo pipefail

export PATH="/usr/bin:/bin:/usr/sbin:/sbin"

SUPPORT_DIR="/Library/Application Support/KeepAwake"
SESSION_FILE="/var/run/keepawake-session.env"
PID_FILE="/var/run/keepawake-watchdog.pid"
AUTOSTOP_FILE="${SUPPORT_DIR}/autostop.info"

is_uint() {
    case "${1:-}" in
        ''|*[!0-9]*) return 1 ;;
        *) return 0 ;;
    esac
}

should_sleep_lid_closed() {
    local ioreg_out
    ioreg_out="$(/usr/sbin/ioreg -r -c IOPMrootDomain -d 1 2>/dev/null || true)"
    if printf '%s\n' "$ioreg_out" | /usr/bin/grep -q '"AppleClamshellCausesSleep" = Yes'; then
        return 0
    fi
    if printf '%s\n' "$ioreg_out" | /usr/bin/grep -q '"AppleClamshellState" = Yes'; then
        local batt_out
        batt_out="$(/usr/bin/pmset -g batt 2>/dev/null || true)"
        if printf '%s\n' "$batt_out" | /usr/bin/grep -q "'Battery Power'"; then
            return 0
        fi
    fi
    return 1
}

record_autostop() {
    local reason="$1"
    local detail="${2:-}"
    local now
    now="$(/bin/date +%s)"
    /bin/mkdir -p "$SUPPORT_DIR"
    printf 'ts=%s\nreason=%s\ndetail=%s\n' "$now" "$reason" "$detail" > "${AUTOSTOP_FILE}.tmp"
    /bin/chmod 0644 "${AUTOSTOP_FILE}.tmp"
    /bin/mv -f "${AUTOSTOP_FILE}.tmp" "$AUTOSTOP_FILE"
}

restore_sleep() {
    local allow_sleepnow="${1:-0}"
    /bin/rm -f "$SESSION_FILE" "${SESSION_FILE}.tmp"
    /usr/bin/pmset -a disablesleep 0 >/dev/null 2>&1 || true
    if [ "$allow_sleepnow" = "1" ] && should_sleep_lid_closed; then
        /bin/sleep 1
        /usr/bin/pmset sleepnow >/dev/null 2>&1 || true
    fi
}

stop_watchdog_proc() {
    if [ -f "$PID_FILE" ]; then
        local wd_pid
        wd_pid="$(/bin/cat "$PID_FILE" 2>/dev/null || true)"
        /bin/rm -f "$PID_FILE"
        if is_uint "$wd_pid" && [ "$wd_pid" != "$$" ]; then
            /bin/kill "$wd_pid" >/dev/null 2>&1 || true
        fi
    fi
}

write_session() {
    local owner_pid="$1"
    local deadline="$2"
    local min_batt="$3"
    printf 'OWNER_PID=%s\nDEADLINE=%s\nMIN_BATTERY=%s\n' "$owner_pid" "$deadline" "$min_batt" > "${SESSION_FILE}.tmp"
    /bin/chmod 0600 "${SESSION_FILE}.tmp"
    /bin/mv -f "${SESSION_FILE}.tmp" "$SESSION_FILE"
}

ensure_watchdog_running() {
    if [ -f "$PID_FILE" ]; then
        local wd_pid
        wd_pid="$(/bin/cat "$PID_FILE" 2>/dev/null || true)"
        if is_uint "$wd_pid" && /bin/kill -0 "$wd_pid" >/dev/null 2>&1; then
            return 0
        fi
    fi
    /usr/bin/nohup "$0" watchdog-loop >/dev/null 2>&1 &
    local new_pid=$!
    printf '%s\n' "$new_pid" > "$PID_FILE"
    /bin/chmod 0644 "$PID_FILE"
}

cmd="${1:-status}"

case "$cmd" in
    start|update)
        owner_pid="${2:-}"
        deadline="${3:-0}"
        min_batt="${4:-0}"
        if ! is_uint "$owner_pid" || ! is_uint "$deadline" || ! is_uint "$min_batt"; then
            echo "invalid numeric arguments" >&2
            exit 2
        fi
        if [ "$cmd" = "start" ]; then
            /bin/rm -f "$AUTOSTOP_FILE"
        fi
        write_session "$owner_pid" "$deadline" "$min_batt"
        /usr/bin/pmset -a disablesleep 1
        ensure_watchdog_running
        ;;

    stop)
        auto_sleep="${2:-0}"
        /bin/rm -f "$SESSION_FILE" "${SESSION_FILE}.tmp"
        stop_watchdog_proc
        restore_sleep "$auto_sleep"
        ;;

    clear-autostop)
        /bin/rm -f "$AUTOSTOP_FILE"
        ;;

    boot-cleanup)
        /bin/rm -f "$SESSION_FILE" "${SESSION_FILE}.tmp" "$PID_FILE"
        /usr/bin/pmset -a disablesleep 0 >/dev/null 2>&1 || true
        ;;

    watchdog-loop)
        while [ -f "$SESSION_FILE" ]; do
            OWNER_PID=0
            DEADLINE=0
            MIN_BATTERY=0
            # shellcheck disable=SC1090
            . "$SESSION_FILE" 2>/dev/null || break

            # 1. Owner GUI process exited or crashed -> immediately restore sleep safety
            if ! is_uint "$OWNER_PID" || [ "$OWNER_PID" -le 1 ] || ! /bin/kill -0 "$OWNER_PID" >/dev/null 2>&1; then
                /bin/rm -f "$PID_FILE"
                record_autostop "owner_exit" ""
                restore_sleep "0"
                exit 0
            fi

            # 2. Duration limit reached
            now_ts="$(/bin/date +%s)"
            if is_uint "$DEADLINE" && [ "$DEADLINE" -gt 0 ] && [ "$now_ts" -ge "$DEADLINE" ]; then
                /bin/rm -f "$PID_FILE"
                record_autostop "duration" "$DEADLINE"
                restore_sleep "1"
                exit 0
            fi

            # 3. Battery threshold reached while running on Battery Power
            if is_uint "$MIN_BATTERY" && [ "$MIN_BATTERY" -gt 0 ]; then
                batt_info="$(/usr/bin/pmset -g batt 2>/dev/null || true)"
                if printf '%s\n' "$batt_info" | /usr/bin/grep -q "'Battery Power'"; then
                    cur_pct="$(printf '%s\n' "$batt_info" | /usr/bin/grep -Eo '[0-9]+%' | /usr/bin/head -n1 | /usr/bin/tr -d '%' || true)"
                    if is_uint "$cur_pct" && [ "$cur_pct" -le "$MIN_BATTERY" ]; then
                        /bin/rm -f "$PID_FILE"
                        record_autostop "battery" "$cur_pct"
                        restore_sleep "1"
                        exit 0
                    fi
                fi
            fi

            /bin/sleep 3
        done
        /bin/rm -f "$PID_FILE"
        ;;

    status)
        sleep_disabled="0"
        if /usr/sbin/ioreg -r -c IOPMrootDomain -d 1 2>/dev/null | /usr/bin/grep -q '"SleepDisabled" = Yes'; then
            sleep_disabled="1"
        fi
        printf 'installed=1\nsleep_disabled=%s\n' "$sleep_disabled"
        ;;

    *)
        echo "unknown command: $cmd" >&2
        exit 2
        ;;
esac
