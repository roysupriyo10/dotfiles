#!/usr/bin/env bash
#
# Reload the Sway configuration and re-apply monitor layout.
# Bound to Super+Shift+C.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Sway is too busy to pass keys on for a moment while it reloads, and an app counts a tapped key
# again until it hears that it was let go. The reload itself sets the rate from the config again.
swaymsg 'input type:keyboard repeat_rate 0' >/dev/null

# Reload static config (backgrounds, keybindings, ...).
swaymsg reload >/dev/null

# Machines without a shikane config: re-select modes and lay the outputs out again
# (a no-op when /etc/shikane/config.toml exists).
"$SCRIPT_DIR/apply-monitors.sh"
