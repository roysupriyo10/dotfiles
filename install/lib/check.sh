# ./install.sh --check — report what isn't set up, changing nothing.
# Exits 1 when anything is missing. Steps without a check_hook_<name> are
# listed as not checked.

CHECK_PROBLEMS=0
check_ok() { printf 'install.sh:   ok       %s\n' "$*"; }
check_note() { printf 'install.sh:   -        %s\n' "$*"; }
check_bad() {
  printf 'install.sh:   MISSING  %s\n' "$*" >&2
  CHECK_PROBLEMS=$((CHECK_PROBLEMS + 1))
}

check_repo() {
  log "repository"
  branch=$(git -C "$DOTFILES" branch --show-current)
  if [ "$branch" = master ]; then check_ok "on master"; else check_bad "on ${branch:-a detached HEAD}, not master"; fi
  if [ -z "$(git -C "$DOTFILES" status --porcelain --untracked-files=no)" ]; then
    check_ok "no local edits (submodules included)"
  else
    check_bad "local edits; the next install can't pull until they're committed or stashed"
  fi
  remote=$(GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="ssh -o BatchMode=yes" \
    git -C "$DOTFILES" ls-remote origin refs/heads/master 2>/dev/null | cut -f1)
  head=$(git -C "$DOTFILES" rev-parse HEAD)
  if [ -z "$remote" ]; then
    check_note "couldn't reach GitHub to compare"
  elif [ "$remote" = "$head" ]; then
    check_ok "same as GitHub's master"
  elif git -C "$DOTFILES" merge-base --is-ancestor "$remote" HEAD 2>/dev/null; then
    check_bad "commits here that aren't on GitHub"
  else
    check_bad "GitHub has newer commits; run ./install.sh"
  fi
}

check_submodules() {
  log "submodules"
  # A `for`, not a pipe into `while`: the pipe's subshell would lose check_bad's count.
  for path in $(git -C "$DOTFILES" submodule status 2>/dev/null | awk '{ print $2 }'); do
    reason=$(submodule_status_reason "$path")
    if [ "$reason" != ok ]; then
      check_bad "$path: $reason"
      continue
    fi
    case "$(submodule_publish_state "$path")" in
      unpublished) check_bad "$path: the commit dotfiles points at isn't on GitHub; push it from the machine that has it" ;;
      published) check_ok "$path" ;;
      *)
        check_ok "$path"
        check_note "$path: couldn't reach its repository to confirm that commit is on GitHub"
        ;;
    esac
  done
  for setting in $SUBMODULE_GIT_SETTINGS; do
    if submodule_git_setting_applied "$setting"; then
      check_ok "git ${setting%%=*} = ${setting#*=}"
    else
      check_bad "git ${setting%%=*} = ${setting#*=} (for the dotfiles checkout)"
    fi
  done
}

_check_manifest_line() {
  line=$(expand_manifest_line "$1")
  set -- $line
  if [ "$1" = LINUX ] || [ "$1" = DARWIN ]; then
    platform_matches "$1" || return 0
    shift
  fi
  kind=$1 target=$2 dest=${3:-}
  case "$kind" in
    LINK)
      want=$(abspath "$DOTFILES/$target")
      if [ "$(readlink "$dest" 2>/dev/null)" = "$want" ]; then check_ok "$dest"; else check_bad "$dest -> $want"; fi
      ;;
    MIRROR)
      [ -d "$DOTFILES/$target" ] || return 0
      total=0 linked=0
      for file in $(cd "$DOTFILES/$target" && find . -type f ! -path './.git/*' | sed 's|^\./||'); do
        total=$((total + 1))
        [ "$(readlink "$dest/$file" 2>/dev/null)" = "$DOTFILES/$target/$file" ] && linked=$((linked + 1))
      done
      if [ "$linked" = "$total" ]; then check_ok "$dest ($total files)"; else check_bad "$dest ($linked of $total files linked)"; fi
      ;;
    HOOK)
      if command -v "check_hook_$(printf '%s' "$target" | tr - _)" >/dev/null 2>&1; then
        log "step: $target"
        "check_hook_$(printf '%s' "$target" | tr - _)"
      else
        check_note "step $target: not checked"
      fi
      ;;
  esac
}

check_hook_claude() {
  live="${CLAUDE_HOME:-$HOME/.claude}/settings.json"
  if jq -e -s '(.[0] * .[1]) == .[0]' "$live" "$DOTFILES/.claude/settings.shared.json" >/dev/null 2>&1; then
    check_ok "shared Claude settings applied"
  else
    check_bad "shared Claude settings ($live)"
  fi
}

check_hook_rpaste() {
  set -- --check --config "$INSTALL_DIR/rpaste.conf"
  [ "${RPASTE_NATIVE:-1}" = 1 ] || set -- "$@" --path-only
  if [ -x "$DOTFILES/rpaste/install.sh" ] && "$DOTFILES/rpaste/install.sh" "$@"; then
    check_ok "rpaste"
  else
    check_bad "rpaste (see its report above)"
  fi
}

check_hook_private() {
  if [ -d "$DOTFILES/private/.git" ]; then
    if [ -s "$HOME/.config/dotfiles/env.sh" ]; then check_ok "dotfiles-private settings written"; else check_bad "dotfiles-private settings (~/.config/dotfiles/env.sh)"; fi
  elif GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="ssh -o BatchMode=yes" git ls-remote "$DOTFILES_PRIVATE_URL" >/dev/null 2>&1; then
    check_bad "dotfiles-private isn't cloned yet"
  else
    check_ok "dotfiles-private isn't readable from this account; using defaults"
  fi
}

check_hook_tmux_plugins() {
  if [ -d "$HOME/.config/tmux/plugins/tpm/.git" ]; then check_ok "tmux plugin manager"; else check_bad "tmux plugin manager"; fi
}

check_hook_ssh_client() {
  if grep -qF "$SSH_CLIENT_MARK_BEGIN" "$HOME/.ssh/config" 2>/dev/null; then check_ok "ssh client settings included"; else check_bad "ssh client settings"; fi
}

run_checks() {
  check_repo
  check_submodules
  log "links and steps"
  each_config_line "$INSTALL_DIR/manifest" _check_manifest_line
  if [ "$CHECK_PROBLEMS" -gt 0 ]; then
    log "$CHECK_PROBLEMS thing(s) to fix; ./install.sh sets them up" >&2
    return 1
  fi
  log "everything checked is in place"
}
