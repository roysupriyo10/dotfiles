# dotfiles-private — per-profile settings, kept in a separate private repo.
#
# Cloned into $DOTFILES/private (ignored here) when this account can read it,
# updated on every run, and its install.sh writes ~/.config/dotfiles/env.sh.
# Accounts without access skip it and work with the defaults. It is a plain
# clone rather than a submodule so private changes never need a commit here.

DOTFILES_PRIVATE_URL="${DOTFILES_PRIVATE_URL:-github.com:roysupriyo10/dotfiles-private.git}"

# Some accounts can read just the dictation client. Keep their standalone
# checkout separate from the private submodule and the paired client data.
install_standalone_transcription() {
  [ "${TRANSCRIPTION_INSTALL:-1}" = 1 ] || return 0
  local base="$HOME/.local/share/transcription"
  local url="${TRANSCRIPTION_REPO_URL:-github.com:roysupriyo10/transcription.git}"
  local source="$base/source"
  if [ -d "$source/.git" ]; then
    GIT_TERMINAL_PROMPT=0 git -C "$source" pull -q --ff-only ||
      log "keeping the current transcription client checkout" >&2
  elif GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="ssh -o BatchMode=yes" \
      git ls-remote "$url" HEAD >/dev/null 2>&1; then
    mkdir -p "$base" || return 1
    git clone -q "$url" "$source" || return 1
  elif [ -x "$base/package/install.sh" ]; then
    source="$base/package"
  else
    return 0
  fi
  "$source/install.sh"
}

run_hook_private() {
  dir="$DOTFILES/private"
  if [ ! -d "$dir/.git" ]; then
    if ! GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="ssh -o BatchMode=yes" \
        git ls-remote "$DOTFILES_PRIVATE_URL" >/dev/null 2>&1; then
      log "dotfiles-private isn't readable from this account — using defaults"
      install_standalone_transcription
      return $?
    fi
    log "cloning dotfiles-private"
    git clone -q "$DOTFILES_PRIVATE_URL" "$dir" || return 1
  elif ! git -C "$dir" pull -q --ff-only; then
    log "warning: could not update $dir; using it as it is" >&2
  fi
  if [ ! -x "$dir/install.sh" ]; then
    log "warning: $dir/install.sh is missing" >&2
    return 1
  fi
  "$dir/install.sh"
}
