#!/usr/bin/env bash
# Open foot sized for the output it will appear on (the focused one).
# foot has no per-output font size, so pick a config at launch:
# foot/outputs/<output>.ini if one exists, else foot.ini. A window keeps its
# size if moved later; Ctrl+Shift+N inherits the config of its parent window.
output=$(swaymsg -t get_outputs 2>/dev/null | jq -r '.[] | select(.focused) | .name')
conf="$HOME/.config/foot/outputs/$output.ini"
if [[ -n "$output" && -f "$conf" ]]; then
  exec foot --config="$conf" "$@"
fi
exec foot "$@"
