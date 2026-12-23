#!/usr/bin/env bash
# Dotfiles install orchestrator.
#
# Normally invoked via bootstrap.sh (which pulls origin/master first, then
# execs this with --no-sync so the freshly-pulled code runs). Can also be run
# directly, in which case it pulls itself (subject to one-run self-update lag).
#
# Phases:
#   0. git pull (skipped with --no-sync; bootstrap.sh already pulled)
#   1. submodules (init missing only; never reset deviated checkouts), and the
#      git settings that make a dotfiles push carry the submodule commits
#   2. lndir
#   3. toolchain (fnm/node, pnpm, rustup, PKG tools, tm, dm)
#   4. manifest: LINK + MIRROR (skipped when submodule-deps not ready)
#   5. manifest: HOOK (cursor/claude — need jq; darwin-keymap — LaunchAgent + hidutil;
#      darwin-appearance — LaunchAgent + swiftc; tmux-plugins — clones TPM;
#      gopass — the git pull setting its store needs;
#      git — global core.hooksPath for the shared commit-msg hook;
#      ssh-server — sshd/sysctl drop-ins, needs sudo; ssh-client — ~/.ssh include;
#      system — root-owned config from system/<hostname>/, needs sudo)
#
# Flags:
#   --migrate-tm   run `tm migrate` after building tm
#   --no-sync      skip the git pull (used by bootstrap.sh)
#   --rpaste-native install optional native clipboard support (Xvfb on Linux)
#   --check        report what isn't set up and change nothing (no pull)
set -euo pipefail

INSTALL_DIR="$(CDPATH= cd -- "$(dirname "$0")" && pwd)"
DOTFILES="$(CDPATH= cd -- "$INSTALL_DIR/.." && pwd)"
OS="$(uname)"
PNPM_HOME="${PNPM_HOME:-$HOME/.local/share/pnpm}"
FNM_DIR="${FNM_DIR:-$HOME/.local/share/fnm}"
INSTALL_FNM_SHELL="${INSTALL_FNM_SHELL:-bash}"
MIGRATE_TM=0
RPASTE_NATIVE="${RPASTE_NATIVE:-1}"
SYNC=1

# shellcheck source=lib/common.sh
. "$INSTALL_DIR/lib/common.sh"
# shellcheck source=lib/parse.sh
. "$INSTALL_DIR/lib/parse.sh"
# shellcheck source=lib/require.sh
. "$INSTALL_DIR/lib/require.sh"
# shellcheck source=lib/env.sh
. "$INSTALL_DIR/lib/env.sh"
# shellcheck source=lib/brew.sh
. "$INSTALL_DIR/lib/brew.sh"
# shellcheck source=lib/pkg.sh
. "$INSTALL_DIR/lib/pkg.sh"
# shellcheck source=lib/submodules.sh
. "$INSTALL_DIR/lib/submodules.sh"
# shellcheck source=lib/sync.sh
. "$INSTALL_DIR/lib/sync.sh"
# shellcheck source=lib/deps.sh
. "$INSTALL_DIR/lib/deps.sh"
# shellcheck source=lib/lndir.sh
. "$INSTALL_DIR/lib/lndir.sh"
# shellcheck source=lib/darwin.sh
. "$INSTALL_DIR/lib/darwin.sh"
# shellcheck source=lib/cursor.sh
. "$INSTALL_DIR/lib/cursor.sh"
# shellcheck source=lib/claude.sh
. "$INSTALL_DIR/lib/claude.sh"
# shellcheck source=lib/codex.sh
. "$INSTALL_DIR/lib/codex.sh"
# shellcheck source=lib/agy.sh
. "$INSTALL_DIR/lib/agy.sh"
# shellcheck source=lib/rpaste.sh
. "$INSTALL_DIR/lib/rpaste.sh"
# shellcheck source=lib/private.sh
. "$INSTALL_DIR/lib/private.sh"
# shellcheck source=lib/firecrawl.sh
. "$INSTALL_DIR/lib/firecrawl.sh"
# shellcheck source=lib/gopass.sh
. "$INSTALL_DIR/lib/gopass.sh"
# shellcheck source=lib/git.sh
. "$INSTALL_DIR/lib/git.sh"
# shellcheck source=lib/tmux-plugins.sh
. "$INSTALL_DIR/lib/tmux-plugins.sh"
# shellcheck source=lib/ssh.sh
. "$INSTALL_DIR/lib/ssh.sh"
# shellcheck source=lib/system.sh
. "$INSTALL_DIR/lib/system.sh"
# shellcheck source=lib/manifest.sh
. "$INSTALL_DIR/lib/manifest.sh"
# shellcheck source=lib/check.sh
. "$INSTALL_DIR/lib/check.sh"
# shellcheck source=lib/toolchain.sh
. "$INSTALL_DIR/lib/toolchain.sh"

for arg in "$@"; do
  case "$arg" in
    --migrate-tm) MIGRATE_TM=1 ;;
    --no-sync) SYNC=0 ;;
    --rpaste-native) RPASTE_NATIVE=1 ;;
    --check) CHECK=1 ;;
    *)
      log "unknown flag: $arg" >&2
      exit 1
      ;;
  esac
done

cd "$DOTFILES"

if [ "${CHECK:-0}" = 1 ]; then
  install_env
  run_checks
  exit $?
fi

if [ "$SYNC" = 1 ]; then
  sync_dotfiles
fi
ensure_submodules
configure_submodule_git
install_env
ensure_lndir

if ! have_lndir; then
  log "lndir not available after install" >&2
  exit 1
fi

apply_toolchain
apply_manifest_sync
verify_kitty_ssh_conf
link_kitty_os_conf
link_alacritty_os_toml
link_ghostty_os_conf

if [ "$MIGRATE_TM" = 1 ]; then
  migrate_tmux_manager_config
fi

FAILED_HOOKS=""
apply_manifest_hooks
seed_appearance_themes

if [ -n "$FAILED_HOOKS" ]; then
  log "finished, but these steps failed:$FAILED_HOOKS (see the messages above)" >&2
  exit 1
fi
log "done."
