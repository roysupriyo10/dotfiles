#!/usr/bin/env bash
# Idle sleep, run by swayidle (config.d/99-autostart.conf):
#
#   start   nothing held: suspend now. swayidle's before-sleep locks first and
#           the kernel turns the panel off, so nothing else touches the outputs.
#           keep-awake holds a command (an agent run, a build): lock, turn the
#           displays off, and suspend once the last hold ends.
#   cancel  back at the machine: stop that wait. The displays are on by then:
#           what turned them off lights them at the first key or touch.
#
# Only machines with a battery ever suspend from idle.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=awake-holders.sh
source "$SCRIPT_DIR/awake-holders.sh"

POWER_DIR="${POWER_SUPPLY_DIR:-/sys/class/power_supply}"
DISPLAY_POWER="${DISPLAY_POWER:-$SCRIPT_DIR/display-power.sh}"
WAITER="$AWAKE_DIR/.suspend-waiter"
POLL="${IDLE_SUSPEND_POLL:-15}"

has_battery() {
    local supply
    for supply in "$POWER_DIR"/*; do
        [[ "$(cat "$supply/type" 2>/dev/null)" == Battery ]] || continue
        # Mice and headsets report a battery too, with scope "Device".
        [[ "$(cat "$supply/scope" 2>/dev/null)" == Device ]] || return 0
    done
    return 1
}

# A display that can't be reached must not stop the machine from sleeping.
displays_off() {
    "$DISPLAY_POWER" off || echo "idle-suspend: turning the displays off failed" >&2
}

suspend() {
    systemctl suspend-then-hibernate
}

waiter_pid() {
    local pid recorded
    [[ -f "$WAITER" ]] || return 1
    read -r pid recorded < "$WAITER" || true
    [[ -n "${pid:-}" && "$(awake_starttime "$pid" 2>/dev/null)" == "${recorded:-x}" ]] || return 1
    printf '%s' "$pid"
}

wait_for_holds() {
    printf '%s %s\n' "$BASHPID" "$(awake_starttime "$BASHPID")" > "$WAITER"
    trap 'rm -f "$WAITER"' EXIT
    trap 'exit 0' TERM
    while [[ -n "$(awake_labels)" ]]; do
        sleep "$POLL" &
        wait $! || true
    done
    suspend
}

start() {
    has_battery || { displays_off; return 0; }
    if [[ -z "$(awake_labels)" ]]; then
        suspend
        return 0
    fi
    displays_off
    waiter_pid >/dev/null && return 0
    mkdir -p "$AWAKE_DIR"
    # In the background: swayidle -w blocks until this script returns, and it
    # has to stay free to run cancel.
    wait_for_holds </dev/null >/dev/null 2>&1 &
}

cancel() {
    local pid
    if pid=$(waiter_pid); then
        kill "$pid" 2>/dev/null || true
    fi
    rm -f "$WAITER"
}

case "${1:-}" in
    start) start ;;
    cancel) cancel ;;
    *)
        echo "usage: idle-suspend.sh start|cancel" >&2
        exit 1
        ;;
esac
