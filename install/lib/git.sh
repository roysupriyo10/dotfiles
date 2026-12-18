# Git global hooks — lib/git.sh
#
# The manifest mirrors git/hooks into ~/.config/git/hooks (keeping any
# machine-local hooks alongside the shared commit-msg hook). This step points
# global git at that directory via core.hooksPath so every repository on the
# machine enforces single-line, attribution-free commit messages.

_git_hooks_dir() {
  printf '%s\n' "$HOME/.config/git/hooks"
}

_git_hooks_path() {
  git config --global --get core.hooksPath 2>/dev/null || true
}

run_hook_git() {
  want=$(_git_hooks_dir)
  current=$(_git_hooks_path)
  if [ "$current" = "$want" ]; then
    return 0
  fi
  log "git: setting global core.hooksPath=$want"
  git config --global core.hooksPath "$want"
}

check_hook_git() {
  want=$(_git_hooks_dir)
  current=$(_git_hooks_path)
  if [ "$current" = "$want" ]; then
    check_ok "global git hooksPath ($want)"
  else
    check_bad "global git core.hooksPath is ${current:-unset} (want $want)"
  fi
  if [ -x "$want/commit-msg" ]; then
    check_ok "global commit-msg hook is executable"
  else
    check_bad "global commit-msg hook ($want/commit-msg) missing or not executable"
  fi
}
