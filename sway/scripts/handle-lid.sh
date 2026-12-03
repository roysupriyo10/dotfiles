#!/usr/bin/env bash
#
# handle-lid.sh — keep the laptop panel off while docked, and bring it back
# when the lid opens.
#
# Docked (see dock-state.sh): lid closed AND (AC/USB-C power OR an external
# monitor). While docked the panel is re-checked every POLL_INTERVAL and
# switched off again if anything lit it. When the lid opens, the panel is
# enabled and powered on. Undocking by unplugging power with the lid still
# closed changes nothing (the panel stays off).
#
# Run by sway-lid.service, which Sway starts from config.d/99-autostart.conf.
# Logs: journalctl --user -u sway-lid -t sway-dock

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APPLY_MONITORS="${APPLY_MONITORS:-$SCRIPT_DIR/apply-monitors.sh}"
POLL_INTERVAL="${POLL_INTERVAL:-0.5}"

# shellcheck source=sway-ipc.sh
source "$SCRIPT_DIR/sway-ipc.sh"
# shellcheck source=dock-state.sh
source "$SCRIPT_DIR/dock-state.sh"

wait_for_sway() {
    local i
    for (( i = 1; i <= 60; i++ )); do
        if ensure_sway 2>/dev/null; then
            return 0
        fi
        sleep 1
    done
    dock_log "Sway IPC not available"
    return 1
}

restore_laptop_output() {
    local laptop
    laptop=$(laptop_output)
    dock_log "lid open: enabling and powering on $laptop"
    swaymsg output "$laptop" enable >/dev/null 2>&1 || true
    swaymsg output "$laptop" power on >/dev/null 2>&1 || true
    "$APPLY_MONITORS" >/dev/null 2>&1 || true
}

main() {
    wait_for_sway

    local was_docked=""
    while true; do
        if ensure_sway 2>/dev/null; then
            if is_docked; then
                [[ "$was_docked" == yes ]] || dock_log "docked: keeping $(laptop_output) off"
                enforce_dock_policy
                was_docked=yes
            else
                if [[ "$was_docked" == yes ]] && ! lid_closed; then
                    restore_laptop_output
                fi
                [[ "$was_docked" == no ]] || dock_log "not docked"
                was_docked=no
            fi
        fi
        sleep "$POLL_INTERVAL"
    done
}

main "$@"
