#!/usr/bin/env bash
#
# Reload the Sway configuration and re-apply monitor layout.
# Bound to Super+Shift+C.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Sway is too busy to pass keys on for a moment while it reloads, and an app counts a tapped key
# again until it hears that it was let go. The reload itself sets the rate from the config again.
swaymsg 'input type:keyboard repeat_rate 0' >/dev/null

# With the lid closed the laptop's screen is off, which the config doesn't know: the reload would
# light it until handle-lid.sh turns it off again. So the config says so for this once.
panel_off="$XDG_RUNTIME_DIR/sway-panel-off.conf"
trap 'rm -f "$panel_off"' EXIT
swaymsg -t get_outputs | jq -r '
    select(any(.active)) | .[] | select(.active | not) | select(.name | test("^(eDP|LVDS|DSI)"))
    | "output \(.name) disable"' >"$panel_off"

# Reload static config (backgrounds, keybindings, ...). It is read again a moment after this
# returns.
swaymsg reload >/dev/null
sleep 0.5

# Machines without a saved layout: re-select modes and lay the outputs out again
# (a no-op when /etc/sway/config.d/displays.conf exists).
"$SCRIPT_DIR/apply-monitors.sh"
