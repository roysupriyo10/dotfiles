# Root-owned config for one machine — lib/system.sh
#
# system/<hostname>/ holds what a machine needs outside $HOME:
#   root/      mirrors /: every file is copied to the same path (755 when it is
#              executable in the repo, 644 otherwise)
#   packages   one package per line
#   units      "enable <unit>" or "mask <unit>" per line
#   check.sh   optional: extra --check lines, for what no script can set
# A machine without a folder is skipped.
#
# Idempotent: a file is written only when it differs, and a service is reloaded
# or the boot image rebuilt only when one of its files changed. Files are copied,
# not linked: they are root-owned, and some are read before /home is there.

# Tests install into a directory instead of /; nothing is reloaded then.
SYSTEM_ROOT="${SYSTEM_ROOT:-}"

system_dir() {
  dir="$DOTFILES/system/${SYSTEM_HOST:-$(uname -n)}"
  [ "$OS" = Linux ] && [ -d "$dir/root" ] && printf '%s\n' "$dir"
}

_system_sudo() {
  if [ -n "$SYSTEM_ROOT" ] || [ "$(id -u)" = 0 ]; then "$@"; else sudo "$@"; fi
}

_system_files() { (cd "$1/root" && find . -type f | sed 's|^\./||' | sort); }
_system_lines() { [ ! -f "$1" ] || sed 's/#.*//; s/[[:space:]]*$//; /^$/d' "$1"; }
_system_mode() { if [ -x "$1" ]; then echo 755; else echo 644; fi; }

_system_current() {
  cmp -s "$1" "$2" 2>/dev/null && [ "$(stat -c %a "$2")" = "$(_system_mode "$1")" ]
}

_system_unit_ok() {
  state=$(systemctl is-enabled "$2" 2>/dev/null)
  case "$1" in
    enable) [ "$state" = enabled ] ;;
    mask) [ "$state" = masked ] ;;
  esac
}

# _system_reload <file with the changed paths>
_system_reload() {
  changed() { grep -qE "^($1)" "$changed_list"; }
  changed_list=$1
  if changed 'etc/systemd/system/'; then _system_sudo systemctl daemon-reload; fi
  if changed 'etc/systemd/logind.conf.d/'; then _system_sudo systemctl reload systemd-logind; fi
  if changed 'etc/udev/'; then _system_sudo udevadm control --reload; fi
  if changed 'etc/sysctl.d/'; then _system_sudo sysctl -q --system; fi
  if changed 'etc/NetworkManager/' && systemctl is-active -q NetworkManager; then _system_sudo nmcli general reload; fi
  if changed 'etc/tlp.d/'; then _system_sudo tlp start >/dev/null; fi
  if changed 'etc/bluetooth/|etc/systemd/system/bluetooth.service.d/' && systemctl is-active -q bluetooth; then
    log "restarting bluetooth (devices reconnect)"
    _system_sudo systemctl restart bluetooth
  fi
  if changed 'etc/modprobe.d/|etc/mkinitcpio.conf.d/|etc/udev/'; then
    log "rebuilding the boot image"
    _system_sudo mkinitcpio -P || return 1
    log "reboot to use the new boot settings"
  fi
}

run_hook_system() {
  dir=$(system_dir) || return 0
  failed=0

  if [ -z "$SYSTEM_ROOT" ]; then
    for pkg in $(_system_lines "$dir/packages"); do
      pkg_install "$pkg" || failed=1
    done
  fi

  changed=$(mktemp) || return 1
  for file in $(_system_files "$dir"); do
    src="$dir/root/$file"
    dst="$SYSTEM_ROOT/$file"
    ! _system_current "$src" "$dst" || continue
    log "installing /$file"
    if _system_sudo install -D -m "$(_system_mode "$src")" "$src" "$dst"; then
      printf '%s\n' "$file" >> "$changed"
    else
      failed=1
    fi
  done

  if [ -z "$SYSTEM_ROOT" ]; then
    if [ -s "$changed" ]; then _system_reload "$changed" || failed=1; fi
    _system_lines "$dir/units" > "$changed"
    while read -r action unit <&3; do
      _system_unit_ok "$action" "$unit" || _system_sudo systemctl "$action" "$unit" || failed=1
    done 3< "$changed"
  fi
  rm -f "$changed"
  return "$failed"
}

check_hook_system() {
  dir=$(system_dir) || { check_note "no system config for this machine"; return 0; }
  for file in $(_system_files "$dir"); do
    if _system_current "$dir/root/$file" "$SYSTEM_ROOT/$file"; then check_ok "/$file"; else check_bad "/$file"; fi
  done
  [ -z "$SYSTEM_ROOT" ] || return 0
  for pkg in $(_system_lines "$dir/packages"); do
    pacman -Qi "$pkg" >/dev/null 2>&1 || check_bad "package $pkg"
  done
  units=$(mktemp) || return 1
  _system_lines "$dir/units" > "$units"
  while read -r action unit <&3; do
    if _system_unit_ok "$action" "$unit"; then check_ok "$unit (${action}d)" | sed 's/maskd/masked/'; else check_bad "$unit: not ${action}d"; fi
  done 3< "$units"
  rm -f "$units"
  # shellcheck source=/dev/null
  [ ! -f "$dir/check.sh" ] || . "$dir/check.sh"
}
