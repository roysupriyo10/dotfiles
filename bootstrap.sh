#!/bin/sh
# Bootstrap entry point.
#
# Pulls the repo FIRST, then execs the installer with the freshly-pulled code.
# This avoids the self-update lag: if install/run.sh or its lib/*.sh change,
# the new versions take effect on THIS run (run.sh sources its libs only after
# this pull has completed).
#
# bootstrap.sh itself is intentionally tiny and stable — it is the one file
# that cannot self-update in a single run, so keep changes here minimal.
set -eu

DOTFILES="$(CDPATH= cd -- "$(dirname "$0")" && pwd)"

# --check only reports, so it runs the checkout as it is.
case " $* " in *" --check "*) exec "$DOTFILES/install/run.sh" --no-sync "$@" ;; esac

# Submodules go straight to the versions master records. Fetching each one
# that history passes through breaks on old checkouts: some were never pushed.
echo "bootstrap: pulling origin master..."
git -C "$DOTFILES" -c fetch.recurseSubmodules=false pull origin master --rebase
git -C "$DOTFILES" submodule update --init --recursive --rebase

exec "$DOTFILES/install/run.sh" --no-sync "$@"
