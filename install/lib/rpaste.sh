# rpaste — paste images into agents over SSH. The submodule's installer handles
# its own dependencies and setup; install/rpaste.conf declares what we use.
run_hook_rpaste() {
  installer="$DOTFILES/rpaste/install.sh"
  if [ ! -x "$installer" ]; then
    log "warning: rpaste submodule is missing or too old (git submodule update --init rpaste)" >&2
    return 1
  fi
  if [ "${RPASTE_NATIVE:-1}" = 1 ]; then
    "$installer" --config "$INSTALL_DIR/rpaste.conf"
  else
    "$installer" --config "$INSTALL_DIR/rpaste.conf" --path-only
  fi
}
