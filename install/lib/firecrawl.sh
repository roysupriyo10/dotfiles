# Firecrawl — the self-hosted scraper on statice, for the CLI and for every
# agent (Claude Code, Codex, Antigravity).
#
# The address isn't secret, so it has a default here and in .zshrc/.bashrc
# (keep the three in step). ~/.config/dotfiles/env.sh, written from
# dotfiles-private, can set FIRECRAWL_API_URL, and FIRECRAWL_API_KEY for a
# server that needs one. The CLI reads FIRECRAWL_API_URL from the shell; without
# it, it would quietly use Firecrawl's cloud service.
#
# No skills: `firecrawl init` and `firecrawl setup` are never run. Versions are
# pinned; change them here to update.

FIRECRAWL_CLI_VERSION=1.30.0
FIRECRAWL_MCP_VERSION=3.42.0
FIRECRAWL_DEFAULT_URL=http://statice:3002

# Prints "url<TAB>key" from env.sh, falling back to the default address.
_firecrawl_settings() {
  (
    FIRECRAWL_API_URL="" FIRECRAWL_API_KEY=""
    if [ -r "$HOME/.config/dotfiles/env.sh" ]; then
      . "$HOME/.config/dotfiles/env.sh" >/dev/null 2>&1 || true
    fi
    printf '%s\t%s\n' "${FIRECRAWL_API_URL:-$FIRECRAWL_DEFAULT_URL}" "${FIRECRAWL_API_KEY:-}"
  )
}

_firecrawl_node_ready() {
  command -v node >/dev/null 2>&1 && command -v npx >/dev/null 2>&1 || return 1
  [ "$(node -p 'process.versions.node.split(".")[0]' 2>/dev/null || echo 0)" -ge 22 ]
}

# Where this step installs the CLI: pnpm's global bin, or npm's without pnpm.
_firecrawl_cli_path() {
  if command -v pnpm >/dev/null 2>&1; then
    printf '%s/firecrawl\n' "$(pnpm bin -g 2>/dev/null)"
  else
    printf '%s/bin/firecrawl\n' "$(npm prefix -g 2>/dev/null)"
  fi
}

# Prints why when the CLI isn't the pinned one, first on PATH.
_firecrawl_cli_problem() {
  want=$(_firecrawl_cli_path)
  if [ "$(FIRECRAWL_NO_UPDATE_CHECK=1 "$want" --version 2>/dev/null)" != "$FIRECRAWL_CLI_VERSION" ]; then
    echo "firecrawl CLI $FIRECRAWL_CLI_VERSION isn't installed"
  elif [ "$(command -v firecrawl)" != "$want" ]; then
    echo "another firecrawl ($(command -v firecrawl)) comes first on PATH; remove it, e.g. npm uninstall -g firecrawl-cli"
  fi
}

_firecrawl_cli() {
  if [ "$(FIRECRAWL_NO_UPDATE_CHECK=1 "$(_firecrawl_cli_path)" --version 2>/dev/null)" != "$FIRECRAWL_CLI_VERSION" ]; then
    log "installing firecrawl-cli $FIRECRAWL_CLI_VERSION"
    if command -v pnpm >/dev/null 2>&1; then
      pnpm add -g "firecrawl-cli@$FIRECRAWL_CLI_VERSION" >/dev/null || return 1
    else
      npm install -g "firecrawl-cli@$FIRECRAWL_CLI_VERSION" >/dev/null || return 1
    fi
    hash -r
  fi
  # Versions come from here, not from the CLI updating itself.
  FIRECRAWL_NO_UPDATE_CHECK=1 "$(_firecrawl_cli_path)" update --disable-auto >/dev/null 2>&1 || true
  problem=$(_firecrawl_cli_problem)
  if [ -n "$problem" ]; then
    log "warning: $problem" >&2
    return 1
  fi
}

# The stdio server definition every agent gets, as JSON.
_firecrawl_server() {
  jq -nc --arg version "$FIRECRAWL_MCP_VERSION" --arg url "$1" --arg key "$2" '{
    type: "stdio", command: "npx", args: ["-y", ("firecrawl-mcp@" + $version)],
    env: ({FIRECRAWL_API_URL: $url} + (if $key == "" then {} else {FIRECRAWL_API_KEY: $key} end))
  }'
}

# Whether each agent already has exactly this server.
_firecrawl_claude_ok() {
  jq -e --argjson want "$1" '.mcpServers.firecrawl == $want' "$HOME/.claude.json" >/dev/null 2>&1
}

_firecrawl_codex_ok() {
  current=$(codex mcp get firecrawl --json 2>/dev/null \
    | jq -c '{type: "stdio", command: .transport.command, args: .transport.args, env: .transport.env}' 2>/dev/null) || return 1
  [ -n "$current" ] && jq -en --argjson a "$current" --argjson b "$1" '$a == $b' >/dev/null
}

_firecrawl_agy_ok() {
  jq -e --argjson want "$1" '.mcpServers.firecrawl | {type: "stdio", command, args, env} == $want' \
    "$HOME/.gemini/config/mcp_config.json" >/dev/null 2>&1
}

_firecrawl_claude() {
  server=$1
  _firecrawl_claude_ok "$server" && return 0
  log "adding the Firecrawl connector to Claude Code"
  claude mcp remove -s user firecrawl >/dev/null 2>&1 || true
  claude mcp add-json -s user firecrawl "$server" >/dev/null
}

_firecrawl_codex() {
  server=$1
  _firecrawl_codex_ok "$server" && return 0
  log "adding the Firecrawl connector to Codex"
  codex mcp remove firecrawl >/dev/null 2>&1 || true
  set -- $(printf '%s' "$server" | jq -r '.env | to_entries[] | "--env=\(.key)=\(.value)"')
  codex mcp add "$@" firecrawl -- npx -y "firecrawl-mcp@$FIRECRAWL_MCP_VERSION" >/dev/null 2>&1
}

# agy's add also updates, so it only runs when the stored entry differs.
_firecrawl_agy() {
  server=$1 config="$HOME/.gemini/config/mcp_config.json"
  _firecrawl_agy_ok "$server" && return 0
  # agy writes a new file in place of a link, which would cut Antigravity off
  # from a config shared with other tools (such as Cursor's ~/.agents one).
  if [ -L "$config" ]; then
    log "warning: $config links to $(readlink "$config"); set its firecrawl entry there (command npx, args -y firecrawl-mcp@$FIRECRAWL_MCP_VERSION, env FIRECRAWL_API_URL)" >&2
    return 1
  fi
  log "adding the Firecrawl connector to Antigravity"
  set -- $(printf '%s' "$server" | jq -r '.env | to_entries[] | "--env=\(.key)=\(.value)"')
  # agy can update itself on any run and abort that command; its own switch
  # holds the update for this one call only.
  AGY_CLI_DISABLE_AUTO_UPDATE=1 agy mcp add "$@" firecrawl -- npx -y "firecrawl-mcp@$FIRECRAWL_MCP_VERSION" >/dev/null
  _firecrawl_agy_ok "$server"
}

run_hook_firecrawl() {
  require_cmd jq "the Firecrawl step" || return 1
  if ! _firecrawl_node_ready; then
    log "warning: Firecrawl needs Node 22 or newer (fnm) — skipping" >&2
    return 1
  fi
  settings=$(_firecrawl_settings)
  url=${settings%%"	"*} key=${settings#*"	"}
  server=$(_firecrawl_server "$url" "$key")
  failed=""
  _firecrawl_cli || failed="$failed cli"
  if command -v claude >/dev/null 2>&1; then _firecrawl_claude "$server" || failed="$failed claude"; fi
  if command -v codex >/dev/null 2>&1; then _firecrawl_codex "$server" || failed="$failed codex"; fi
  if command -v agy >/dev/null 2>&1; then _firecrawl_agy "$server" || failed="$failed agy"; fi
  if [ -n "$failed" ]; then
    log "warning: Firecrawl setup failed for:$failed" >&2
    return 1
  fi
}

check_hook_firecrawl() {
  require_cmd jq >/dev/null 2>&1 || { check_bad "jq (needed for Firecrawl)"; return; }
  _firecrawl_node_ready || { check_bad "Node 22 or newer for Firecrawl"; return; }
  settings=$(_firecrawl_settings)
  url=${settings%%"	"*} key=${settings#*"	"}
  server=$(_firecrawl_server "$url" "$key")
  problem=$(_firecrawl_cli_problem)
  if [ -z "$problem" ]; then check_ok "firecrawl CLI $FIRECRAWL_CLI_VERSION ($url)"; else check_bad "$problem"; fi
  for agent in claude codex agy; do
    command -v "$agent" >/dev/null 2>&1 || continue
    if "_firecrawl_${agent}_ok" "$server"; then check_ok "Firecrawl connector in $agent"; else check_bad "Firecrawl connector in $agent"; fi
  done
}
