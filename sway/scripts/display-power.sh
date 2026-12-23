#!/usr/bin/env bash
# Turn laptop/external panels off while keeping the system fully awake (OLED-safe).
# While docked (dock-state.sh) the laptop panel is never turned on: "on" and
# "toggle" act on external displays only, and the dock policy runs after them.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=sway-ipc.sh
source "$SCRIPT_DIR/sway-ipc.sh"
# shellcheck source=dock-state.sh
source "$SCRIPT_DIR/dock-state.sh"

APPLY_MONITORS="${APPLY_MONITORS:-$SCRIPT_DIR/apply-monitors.sh}"

usage() {
    cat <<'EOF'
Usage: display-power.sh <on|off|toggle|status> [--recover]

  on         Power displays on (external ones only while docked)
  off        Lock, then power displays off (system stays awake)
  toggle     Flip current state
  status     Print on, off, or unknown
  --recover  Retry enable/mode/power (for after-resume / stuck outputs)

Works over SSH; finds the graphical session's Sway socket automatically.
EOF
}

log() {
    echo "$*"
    logger -t display-power -- "$*" 2>/dev/null || true
}

# While docked, prints the laptop panel this script must leave off; otherwise
# prints nothing.
panel_held_off() {
    if is_docked; then
        laptop_output
    fi
}

# Docked with no external display counts as active: nothing is meant to be lit.
any_active() {
    local held
    held=$(panel_held_off)
    swaymsg -t get_outputs | jq -e --arg l "$held" '
        [.[] | select(.name != $l)] as $o
        | (($o | length) == 0 and $l != "") or any($o[]; .active == true)' >/dev/null
}

display_power_status() {
    ensure_sway
    local held
    held=$(panel_held_off)
    # Prefer .power over .dpms: after a failed resume every output can be
    # inactive with power=false, which should count as off (so toggle turns on).
    swaymsg -t get_outputs | jq -r --arg l "$held" '
        [.[] | select(.name != $l)] as $o
        | if ($o | length) == 0 then (if $l == "" then "unknown" else "off" end)
          elif any($o[]; .power == true) then "on"
          else "off"
          end'
}

# Run an output command on every display except a panel held off while docked.
on_each_output() {
    local held name
    held=$(panel_held_off)
    if [[ -z "$held" ]]; then
        swaymsg "output * $*" >/dev/null 2>&1 || true
        return 0
    fi
    while IFS= read -r name; do
        [[ -n "$name" ]] || continue
        swaymsg output "$name" "$@" >/dev/null 2>&1 || true
    done < <(swaymsg -t get_outputs | jq -r --arg l "$held" '.[] | select(.name != $l) | .name')
}

recover_outputs() {
    local attempt
    ensure_sway

    for attempt in 1 2 3 4 5 6 7 8; do
        on_each_output enable
        on_each_output power on
        if [[ -x "$APPLY_MONITORS" ]]; then
            "$APPLY_MONITORS" >/dev/null 2>&1 || true
        fi
        on_each_output power on
        enforce_dock_policy

        if any_active; then
            log "display power on (recovered, attempt ${attempt})"
            return 0
        fi
        sleep 1
    done

    log "display power: no active outputs after recover" >&2
    return 1
}

# Lock before the displays go dark. Started through Sway so it also works over SSH.
lock_session() {
    local i
    pgrep -x swaylock >/dev/null && return 0
    swaymsg exec "$HOME/.local/bin/dm lock || swaylock -f -c 000000" >/dev/null
    for i in {1..20}; do
        pgrep -x swaylock >/dev/null && return 0
        sleep 0.1
    done
    log "swaylock did not start; displays off without a lock" >&2
}

set_display_power() {
    local state=$1
    local recover=${2:-0}

    ensure_sway

    # Give DRM/nvidia-resume a moment after system wake before touching outputs.
    if [[ "$recover" == "1" && "$state" == "on" ]]; then
        sleep 2
    fi

    if [[ "$state" == "off" ]]; then
        lock_session
        swaymsg "output * power off" >/dev/null
        log "display power off"
        return 0
    fi

    on_each_output power on
    enforce_dock_policy

    if any_active; then
        if is_docked; then
            log "display power on (docked: $(laptop_output) stays off)"
        else
            log "display power on"
        fi
        return 0
    fi

    # power on reported success but nothing is active (common post-suspend).
    recover_outputs
}

main() {
    local cmd="" recover=0 arg

    for arg in "$@"; do
        case "$arg" in
            --recover) recover=1 ;;
            on|off|toggle|status|-h|--help|help) cmd=$arg ;;
            *)
                usage >&2
                exit 1
                ;;
        esac
    done

    case "${cmd:-}" in
        on)
            set_display_power on "$recover"
            ;;
        off)
            set_display_power off
            ;;
        toggle)
            case "$(display_power_status)" in
                on) set_display_power off ;;
                *) set_display_power on 1 ;;
            esac
            ;;
        status)
            display_power_status
            ;;
        -h|--help|help)
            usage
            ;;
        *)
            usage >&2
            exit 1
            ;;
    esac
}

main "$@"
