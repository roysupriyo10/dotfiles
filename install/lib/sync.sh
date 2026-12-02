# Sync dotfiles repo before bootstrap (set -e propagates failures).

sync_dotfiles() {
  log "pulling origin master..."
  # As in bootstrap.sh: submodules go straight to the recorded versions.
  git -C "$DOTFILES" -c fetch.recurseSubmodules=false pull origin master --rebase
  git -C "$DOTFILES" submodule update --init --recursive --rebase
}
