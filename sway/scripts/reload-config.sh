#!/usr/bin/env bash
#
# Reload the Sway configuration and re-apply monitor layout.
# Bound to Super+Shift+C.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Reload static config (backgrounds, keybindings, ...).
swaymsg reload >/dev/null

# Machines without a saved nwg-displays layout: re-select modes and lay the
# outputs out again (a no-op when ~/.config/sway/outputs exists).
"$SCRIPT_DIR/apply-monitors.sh"
