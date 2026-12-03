#!/usr/bin/env bash
# dock-state.sh — shared "docked" detection and the laptop-panel policy.
#
# Docked = the lid is closed AND (mains/USB-C power is connected OR an external
# monitor is connected). While docked the laptop panel is never lit: it is
# disabled when an external monitor is active (so workspaces move there) and
# powered off otherwise. display-power.sh calls enforce_dock_policy after every
# "on", and handle-lid.sh (sway-lid.service) re-asserts it twice a second, so
# no later command (shortcut, idle/resume hook, reload, manual swaymsg) can
# leave the panel on. Opening the lid ends the docked state.
#
# Source sway-ipc.sh first (ensure_sway).

dock_log() {
    echo "[dock] $*" >&2
    logger -t sway-dock -- "$*" 2>/dev/null || true
}

laptop_output() {
    if [[ -n "${LAPTOP_OUTPUT:-}" ]]; then
        echo "$LAPTOP_OUTPUT"
        return 0
    fi
    local name
    name=$(swaymsg -t get_outputs 2>/dev/null \
        | jq -r '[.[] | select(.name | test("^(eDP|LVDS|DSI)"))][0].name // empty' 2>/dev/null || true)
    echo "${name:-eDP-1}"
}

lid_closed() {
    local out
    out=$(busctl get-property org.freedesktop.login1 /org/freedesktop/login1 \
        org.freedesktop.login1.Manager LidClosed 2>/dev/null || true)
    [[ "$out" == "b true" ]]
}

on_external_power() {
    local psu type online scope
    for psu in /sys/class/power_supply/*; do
        type=$(cat "$psu/type" 2>/dev/null || true)
        [[ "$type" == Mains || "$type" == USB ]] || continue
        scope=$(cat "$psu/scope" 2>/dev/null || true)
        [[ "$scope" == Device ]] && continue
        online=$(cat "$psu/online" 2>/dev/null || true)
        [[ "$online" == 1 ]] && return 0
    done
    return 1
}

external_output_count() {
    local laptop
    laptop=$(laptop_output)
    swaymsg -t get_outputs 2>/dev/null \
        | jq --arg l "$laptop" '[.[] | select(.name != $l)] | length' 2>/dev/null || echo 0
}

is_docked() {
    lid_closed || return 1
    on_external_power && return 0
    [[ "$(external_output_count)" -gt 0 ]]
}

# Idempotent: does nothing unless docked and the panel is actually lit.
enforce_dock_policy() {
    is_docked || return 0
    local laptop state active power ext_active
    laptop=$(laptop_output)
    state=$(swaymsg -t get_outputs 2>/dev/null | jq -r --arg l "$laptop" '
        ([.[] | select(.name == $l)][0] // {}) as $o
        | [($o.active // false), ($o.power // false),
           ([.[] | select(.name != $l and .active == true)] | length)]
        | @tsv' 2>/dev/null) || return 0
    [[ -n "$state" ]] || return 0
    read -r active power ext_active <<<"$state"

    if [[ "$ext_active" -gt 0 ]]; then
        if [[ "$active" == true ]]; then
            dock_log "docked with an external display: disabling $laptop"
            swaymsg output "$laptop" disable >/dev/null 2>&1 || true
        fi
    elif [[ "$active" == true && "$power" == true ]]; then
        dock_log "docked: powering off $laptop"
        swaymsg output "$laptop" power off >/dev/null 2>&1 || true
    fi
}
