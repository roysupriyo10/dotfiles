# desktop-manager build — lib/tools/desktop-manager.sh
#
# dm: volume, brightness and the rest of the desktop, from one command. Only a
# machine with a desktop needs it, so it is skipped where Sway isn't installed.

custom_desktop_manager() {
  dir="$DOTFILES/desktop-manager"
  out="$dir/target/release/dm"
  install_dst="${HOME}/.local/bin/dm"

  command -v sway >/dev/null 2>&1 || return 0

  if ! submodule_ready desktop-manager; then
    log "skipping desktop-manager — $(submodule_status_reason desktop-manager)" >&2
    return 0
  fi

  if ! command -v cargo >/dev/null 2>&1; then
    log "skipping desktop-manager build — cargo not available" >&2
    return 0
  fi

  if [ ! -x "$out" ] || find "$dir/src" "$dir/Cargo.toml" "$dir/Cargo.lock" -type f -newer "$out" \
      -print -quit 2>/dev/null | grep -q .; then
    log "building dm (desktop-manager)..."
    if ! (cd "$dir" && cargo build --release --quiet); then
      log "warning: dm build failed — skipping" >&2
      return 0
    fi
  fi

  if ! cmp -s "$out" "$install_dst"; then
    mkdir -p "$(dirname "$install_dst")"
    rm -f "$install_dst"
    install -m755 "$out" "$install_dst"
  fi
}
