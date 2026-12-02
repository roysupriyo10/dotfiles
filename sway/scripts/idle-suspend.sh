#!/usr/bin/env bash
# Suspend after the idle timeout, but only on battery and never while
# keep-awake holds a command (an agent run, a build). Run by swayidle:
#
#   timeout 600 'idle-suspend.sh start' resume 'idle-suspend.sh cancel'
#
# start waits while anything is held and suspends once nothing is; coming back
# to the machine runs cancel, which stops the wait. The display is not held:
# swayidle still turns it off at its own timeout.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=awake-holders.sh
source "$SCRIPT_DIR/awake-holders.sh"

POWER_DIR="${POWER_SUPPLY_DIR:-/sys/class/power_supply}"
WAITER="$AWAKE_DIR/.suspend-waiter"
POLL="${IDLE_SUSPEND_POLL:-15}"

# On battery: a battery is present and no mains supply is online. Machines
# without a battery never suspend from idle.
on_battery() {
    local supply type battery=0
    for supply in "$POWER_DIR"/*; do
        [[ -r "$supply/type" ]] || continue
        type=$(<"$supply/type")
        case "$type" in
            Mains) [[ "$(cat "$supply/online" 2>/dev/null)" != 1 ]] || return 1 ;;
            Battery) battery=1 ;;
        esac
    done
    (( battery ))
}

start() {
    mkdir -p "$AWAKE_DIR"
    printf '%s %s\n' "$$" "$(awake_starttime $$)" > "$WAITER"
    trap 'rm -f "$WAITER"' EXIT
    while on_battery; do
        if [[ -z "$(awake_labels)" ]]; then
            systemctl suspend-then-hibernate
            return
        fi
        sleep "$POLL"
    done
}

cancel() {
    local pid recorded
    [[ -f "$WAITER" ]] || return 0
    read -r pid recorded < "$WAITER" || true
    if [[ -n "${pid:-}" && "$(awake_starttime "$pid" 2>/dev/null)" == "${recorded:-x}" ]]; then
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
