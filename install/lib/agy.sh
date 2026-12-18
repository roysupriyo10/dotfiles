# Antigravity (agy) shared settings + keybindings wiring.
# The statusline script itself is .local/bin/agent-statusline, mirrored to
# ~/.local/bin by the manifest.
#
# agy uses sparse persistence (it strips keys equal to system defaults when
# rewriting settings.json), so settings.shared.json only holds non-default
# values; lightColorScheme is deleted on merge so adaptive uses its default
# "light" scheme on light backgrounds without fighting sparse persistence.

_agy_merge_settings_filter='
  (.[0]
    | del(.lightColorScheme)
    | if .statusLine | type == "object" then .statusLine |= del(.hideVimModeIndicator) else . end
  ) * .[1]
'

run_hook_agy() {
  AGY_HOME="${AGY_HOME:-$HOME/.gemini/antigravity-cli}"
  SHARED="$DOTFILES/.agy/settings.shared.json"
  LIVE="$AGY_HOME/settings.json"
  KEYS_SHARED="$DOTFILES/.agy/keybindings.json"
  KEYS_LIVE="$AGY_HOME/keybindings.json"

  mkdir -p "$AGY_HOME"

  # legacy symlink from before the script was shared across CLIs
  [ -L "$AGY_HOME/statusline-tokens.sh" ] && rm -f "$AGY_HOME/statusline-tokens.sh"

  if ! command -v jq >/dev/null 2>&1; then
    log "warning: jq required for agy hook — skipping" >&2
    return 0
  fi

  if [ -f "$LIVE" ]; then
    if ! jq -e -s "($_agy_merge_settings_filter) == .[0]" "$LIVE" "$SHARED" >/dev/null 2>&1; then
      tmp="$(mktemp)"
      jq -s "$_agy_merge_settings_filter" "$LIVE" "$SHARED" > "$tmp"
      chmod 600 "$tmp"
      mv "$tmp" "$LIVE"
    fi
  else
    cp "$SHARED" "$LIVE"
    chmod 600 "$LIVE"
  fi

  if [ -f "$KEYS_SHARED" ]; then
    if [ -f "$KEYS_LIVE" ]; then
      if ! jq -e -s '(.[0] * .[1]) == .[0]' "$KEYS_LIVE" "$KEYS_SHARED" >/dev/null 2>&1; then
        tmp="$(mktemp)"
        jq -s '.[0] * .[1]' "$KEYS_LIVE" "$KEYS_SHARED" > "$tmp"
        chmod 600 "$tmp"
        mv "$tmp" "$KEYS_LIVE"
      fi
    else
      cp "$KEYS_SHARED" "$KEYS_LIVE"
      chmod 600 "$KEYS_LIVE"
    fi
  fi
}

check_hook_agy() {
  AGY_HOME="${AGY_HOME:-$HOME/.gemini/antigravity-cli}"
  SHARED="$DOTFILES/.agy/settings.shared.json"
  LIVE="$AGY_HOME/settings.json"
  KEYS_SHARED="$DOTFILES/.agy/keybindings.json"
  KEYS_LIVE="$AGY_HOME/keybindings.json"

  if [ -f "$LIVE" ] && jq -e -s "($_agy_merge_settings_filter) == .[0]" "$LIVE" "$SHARED" >/dev/null 2>&1; then
    check_ok "shared Antigravity settings applied"
  else
    check_bad "shared Antigravity settings ($LIVE)"
  fi

  if [ -f "$KEYS_SHARED" ]; then
    if [ -f "$KEYS_LIVE" ] && jq -e -s '(.[0] * .[1]) == .[0]' "$KEYS_LIVE" "$KEYS_SHARED" >/dev/null 2>&1; then
      check_ok "shared Antigravity keybindings applied"
    else
      check_bad "shared Antigravity keybindings ($KEYS_LIVE)"
    fi
  fi
}
