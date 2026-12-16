# rustup — lib/tools/rustup.sh

RUSTUP_HOME="${RUSTUP_HOME:-$HOME/.rustup}"
CARGO_HOME="${CARGO_HOME:-$HOME/.cargo}"

have_rustup() {
  command -v rustup >/dev/null 2>&1 || [ -x "$CARGO_HOME/bin/rustup" ]
}

custom_rustup() {
  if ! have_rustup; then
    require_cmd curl "rustup install" || return 0
    log "installing rustup..."
    # --no-modify-path: env.sh already loads $CARGO_HOME/env, so the installer
    # must not append it to .bashrc (a dotfiles file), .zshenv, .profile and
    # .bash_profile.
    if ! curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- \
      -y \
      --no-modify-path \
      --default-toolchain stable \
      --profile minimal; then
      log "warning: rustup install failed — skipping" >&2
      return 0
    fi
  fi

  # A fresh install puts cargo and rustup in $CARGO_HOME/bin, which is not on
  # PATH until its env file is loaded.
  case ":$PATH:" in
    *":$CARGO_HOME/bin:"*) ;;
    *)
      # shellcheck disable=SC1091
      [ -f "$CARGO_HOME/env" ] && . "$CARGO_HOME/env"
      ;;
  esac

  if ! command -v cargo >/dev/null 2>&1; then
    log "warning: cargo not available after rustup — skipping" >&2
    return 0
  fi

  rustup default stable >/dev/null 2>&1 \
    || rustup toolchain install stable --profile minimal >/dev/null 2>&1 \
    || true
  # Neovim formats Rust with rustfmt, which the minimal profile leaves out.
  rustup component add rustfmt --toolchain stable >/dev/null 2>&1 || true
}
