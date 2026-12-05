# gopass (the password manager) — lib/gopass.sh
#
# The toolchain installs gopass and the manifest links gopass/config (which
# store to use, how often to sync). This step covers the one thing neither can
# reach: a git setting inside the store itself.
#
# gopass pulls before every push with a plain `git pull`. Git refuses that pull
# once this machine and the remote each hold a commit the other lacks, unless
# the repository says how to combine them. gopass writes pull.rebase=false into
# stores it creates; a store first made by `pass` never got it. Without it, an
# entry added on a machine that has fallen behind stays on that machine, and
# `gopass sync` cannot repair it either.
#
# Only an unset value is filled in; a store where pull.rebase was chosen
# already (either way lets the pull go through) is left alone.
#
# Plain git, not `gopass git`: gopass writes its own config directory the first
# time it runs, which would get in the way of the manifest link.

# The store named in gopass/config.
_gopass_store() {
  printf '%s\n' "$HOME/.password-store"
}

_gopass_store_pull_setting() {
  git -C "$(_gopass_store)" config --get pull.rebase 2>/dev/null
}

run_hook_gopass() {
  store=$(_gopass_store)
  [ -d "$store/.git" ] || return 0
  [ -z "$(_gopass_store_pull_setting)" ] || return 0
  log "password store: setting git pull.rebase=false, as gopass does for its own stores"
  git -C "$store" config --local pull.rebase false
}

check_hook_gopass() {
  if [ ! -d "$(_gopass_store)/.git" ]; then
    check_note "no password store on this profile"
  elif [ -n "$(_gopass_store_pull_setting)" ]; then
    check_ok "password store can pull after falling behind (pull.rebase=$(_gopass_store_pull_setting))"
  else
    check_bad "password store: git pull.rebase is unset, so gopass cannot sync once this machine falls behind"
  fi
}
