# Claude Code statusline + theme wiring. The statusline script itself is
# .local/bin/agent-statusline, mirrored to ~/.local/bin by the manifest.
# Custom themes (.claude/themes/*.json) are copied (not linked — Claude Code
# rejects symlinked theme files) into ~/.claude/themes and selected per system
# appearance by appearance-sync, which keeps custom:gruvbox selected and
# rewrites ~/.claude/themes/gruvbox.json per mode so open sessions repaint live.

run_hook_claude() {
  CLAUDE_HOME="${CLAUDE_HOME:-$HOME/.claude}"
  SHARED="$DOTFILES/.claude/settings.shared.json"
  LIVE="$CLAUDE_HOME/settings.json"

  mkdir -p "$CLAUDE_HOME"

  mkdir -p "$CLAUDE_HOME/themes"
  for theme in "$DOTFILES"/.claude/themes/*.json; do
    [ -f "$theme" ] || continue
    dst="$CLAUDE_HOME/themes/$(basename "$theme")"
    [ -L "$dst" ] && rm -f "$dst"
    cmp -s "$theme" "$dst" 2>/dev/null || cp "$theme" "$dst"
  done

  # legacy symlink from before the script was shared across CLIs
  [ -L "$CLAUDE_HOME/statusline-tokens.sh" ] && rm -f "$CLAUDE_HOME/statusline-tokens.sh"

  if ! command -v jq >/dev/null 2>&1; then
    log "warning: jq required for claude hook — skipping" >&2
    return 0
  fi

  if [ -f "$LIVE" ]; then
    # already up to date when merging every shared setting changes nothing
    if jq -e -s '(.[0] * .[1]) == .[0]' "$LIVE" "$SHARED" >/dev/null 2>&1; then
      return 0
    fi
    tmp="$(mktemp)"
    jq -s '.[0] * .[1]' "$LIVE" "$SHARED" > "$tmp"
    mv "$tmp" "$LIVE"
  else
    cp "$SHARED" "$LIVE"
  fi
}
