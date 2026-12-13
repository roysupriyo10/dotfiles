#!/usr/bin/env bash
# Open Ghostty sized for the output it will appear on (the focused one), like
# foot-launch.sh: ghostty/outputs/<output>.ghostty if one exists, else the
# normal config. A window keeps its size if moved later; Ctrl+Shift+N inherits
# the size of the window it was opened from.
#
# A running Ghostty ignores the config of later launches, so each sized output
# gets its own app id and with it its own process. Only the first window per
# size pays the startup cost; later ones open in the process already running.
output=$(swaymsg -t get_outputs 2>/dev/null | jq -r '.[] | select(.focused) | .name')
conf="${XDG_CONFIG_HOME:-$HOME/.config}/ghostty/outputs/$output.ghostty"
args=()
if [[ -n "$output" && -f "$conf" ]]; then
  args+=(--class="com.mitchellh.ghostty.${output//[^A-Za-z0-9]/_}" --config-file="$conf")
fi
# Arguments (e.g. -e htop) aren't passed on to a running Ghostty, so a launch
# that has any gets a process of its own.
if (($#)); then
  args+=(--gtk-single-instance=false)
else
  args+=(--gtk-single-instance=true)
fi
exec ghostty "${args[@]}" "$@"
