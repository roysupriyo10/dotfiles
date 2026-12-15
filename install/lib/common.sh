# Shared install helpers. Expects INSTALL_DIR, DOTFILES, OS, HOME from run.sh.

log() {
  printf 'install.sh: %s\n' "$*"
}

# Expand ${HOME} in manifest lines before word-splitting.
expand_manifest_line() {
  printf '%s' "$1" | sed "s|\${HOME}|$HOME|g"
}

# Resolve dest paths to absolute paths. Rejects relative results.
resolve_dest() {
  path=$1
  path=${path//\$\{HOME\}/$HOME}
  case "$path" in
    ~/*) path="$HOME${path#~}" ;;
    ~) path="$HOME" ;;
  esac
  case "$path" in
    /*) printf '%s' "$path" ;;
    *)
      log "path is not absolute (use \${HOME}/...): $1" >&2
      return 1
      ;;
  esac
}

abspath() {
  target=$1
  case "$target" in
    /*) printf '%s' "$target" ;;
    *)
      CDPATH= cd -- "$(dirname "$target")" 2>/dev/null || return 1
      printf '%s/%s' "$(pwd)" "$(basename "$target")"
      ;;
  esac
}

_ensure_symlink_abs() {
  link_src=$1
  link_dst=$2
  mkdir -p "$(dirname "$link_dst")"
  if [ -L "$link_dst" ] && [ "$(readlink "$link_dst")" = "$link_src" ]; then
    return 0
  fi
  # ln would put the link inside a real directory; leave it for the user
  # (install.sh --check reports it).
  if [ -d "$link_dst" ] && [ ! -L "$link_dst" ]; then
    log "warning: $link_dst is a directory; move it away so it can link to $link_src" >&2
    return 0
  fi
  # -n replaces a link to a directory instead of writing into that directory.
  ln -sfn "$link_src" "$link_dst"
}

ensure_symlink() {
  link_src=$(abspath "$1") || return 1
  link_dst=$(resolve_dest "$2") || return 1
  _ensure_symlink_abs "$link_src" "$link_dst"
}

# A former LINK points straight back into the checkout. Split it before
# lndir or ln can replace the source files with links to themselves.
_split_mirror_link() (
  local src=$1 dst=$2 work rel
  work=$(mktemp -d "${dst}.migrate.XXXXXXXX") || return 1
  # Include ignored files and move wholly local directories as units.
  # Nothing changes at the destination until Git has supplied the full list.
  if ! git -C "$src" ls-files -z --others --directory -- . > "$work/local"; then
    rm -f "$work/local"
    rmdir "$work"
    return 1
  fi

  mkdir "$work/tree" || return 1
  # Restore staged files if a move or the final directory swap fails.
  rollback_mirror() {
    if [ -L "$work/original" ]; then
      mv "$work/original" "$dst" || return 1
    fi
    while IFS= read -r -d '' rel; do
      rel=${rel%/}
      if [ -e "$work/tree/$rel" ] || [ -L "$work/tree/$rel" ]; then
        mv -n "$work/tree/$rel" "$src/$rel" || return 1
      fi
    done < "$work/local"
    log "mirror migration failed for $dst; inspect $work" >&2
  }
  trap rollback_mirror EXIT
  while IFS= read -r -d '' rel; do
    rel=${rel%/}
    mkdir -p "$(dirname "$work/tree/$rel")" || return 1
    mv "$src/$rel" "$work/tree/$rel" || return 1
  done < "$work/local"

  mv "$dst" "$work/original" || return 1
  mv "$work/tree" "$dst" || return 1
  trap - EXIT
  rm "$work/original" "$work/local" && rmdir "$work"
)

ensure_mirror() {
  mirror_src=$(abspath "$1") || return 1
  mirror_dst=$(resolve_dest "$2") || return 1

  if [ ! -d "$mirror_src" ]; then
    log "warning: mirror source missing, skipping: $mirror_src" >&2
    return 0
  fi

  if [ "$mirror_dst" -ef "$mirror_src" ]; then
    if [ ! -L "$mirror_dst" ]; then
      log "refusing to mirror $mirror_src onto itself" >&2
      return 1
    fi
    _split_mirror_link "$mirror_src" "$mirror_dst" || return 1
  fi

  mkdir -p "$mirror_dst"
  lndir -silent "$mirror_src" "$mirror_dst" 2>/dev/null || true

  (
    cd "$mirror_src" || exit 0
    find . -type f ! -path './.git/*' -print | while IFS= read -r rel; do
      rel="${rel#./}"
      [ -n "$rel" ] || continue
      _ensure_symlink_abs "$mirror_src/$rel" "$mirror_dst/$rel"
    done
  )

  # Prune dangling symlinks left behind when a repo file is deleted.
  # Only remove broken links that point back into THIS mirror source, so
  # user-created files, real dirs, and unrelated symlinks are never touched.
  (
    cd "$mirror_dst" 2>/dev/null || exit 0
    find . -type l ! -path './.git/*' -print | while IFS= read -r rel; do
      rel="${rel#./}"
      [ -n "$rel" ] || continue
      link="$mirror_dst/$rel"
      [ -e "$link" ] && continue
      tgt=$(readlink "$link") || continue
      case "$tgt" in
        "$mirror_src"/*) rm -f "$link" ;;
      esac
    done
  )
}

platform_matches() {
  prefix="$1"
  case "$prefix" in
    LINUX) [ "$OS" = Linux ] ;;
    DARWIN) [ "$OS" = Darwin ] ;;
    *) return 1 ;;
  esac
}

# kitty.conf does `include os.conf`; link it to the right platform file.
# Relative target so it resolves inside ~/.config/kitty (where macos.conf /
# linux.conf are themselves lndir symlinks back to the repo).
link_kitty_os_conf() {
  conf_dir="$HOME/.config/kitty"
  [ -d "$conf_dir" ] || return 0

  case "$OS" in
    Darwin) target="macos.conf" ;;
    Linux) target="linux.conf" ;;
    *) return 0 ;;
  esac

  [ -f "$conf_dir/$target" ] || return 0
  ln -sf "$target" "$conf_dir/os.conf"
}

# alacritty.toml imports os.toml; link it to the right platform file.
# Relative target so it resolves inside ~/.config/alacritty (where macos.toml /
# linux.toml are themselves lndir symlinks back to the repo).
link_alacritty_os_toml() {
  conf_dir="$HOME/.config/alacritty"
  [ -d "$conf_dir" ] || return 0

  case "$OS" in
    Darwin) target="macos.toml" ;;
    Linux) target="linux.toml" ;;
    *) return 0 ;;
  esac

  [ -f "$conf_dir/$target" ] || return 0
  ln -sf "$target" "$conf_dir/os.toml"
}

# config.ghostty includes os.ghostty; link it to the right platform file.
# Relative target so it resolves inside ~/.config/ghostty (where macos.ghostty /
# linux.ghostty are themselves lndir symlinks back to the repo).
link_ghostty_os_conf() {
  conf_dir="$HOME/.config/ghostty"
  [ -d "$conf_dir" ] || return 0

  case "$OS" in
    Darwin) target="macos.ghostty" ;;
    Linux) target="linux.ghostty" ;;
    *) return 0 ;;
  esac

  [ -f "$conf_dir/$target" ] || return 0
  ln -sf "$target" "$conf_dir/os.ghostty"
}

# alacritty.toml / kitty.conf / tmux.conf also import theme.{toml,conf}, and
# bat's / fzf's whole config is the per-mode file; appearance-sync owns those symlinks
# at runtime, but seed them here so a fresh install never has a dangling import
# (and Linux hosts without a watcher still get the right palette at install time).
seed_appearance_themes() {
  sync="$HOME/.local/bin/appearance-sync"
  if [ -x "$sync" ]; then
    PATH="$HOME/.local/bin:$PATH" "$sync" || true
    return 0
  fi
  for pair in "alacritty:theme.toml:dark.toml" "kitty:theme.conf:dark.conf" \
              "tmux:theme.conf:dark.conf" "bat:config:dark" "fzf:theme:dark" \
              "foot:theme.ini:dark.ini"; do
    app=${pair%%:*} rest=${pair#*:}
    link=${rest%%:*} target=${rest##*:}
    conf_dir="$HOME/.config/$app"
    [ -d "$conf_dir/themes" ] || continue
    [ -e "$conf_dir/$link" ] || ln -sf "themes/$target" "$conf_dir/$link"
  done
}

# kitty/ssh.conf must live under ~/.config/kitty/ — not ~/.ssh/.
verify_kitty_ssh_conf() {
  src="$DOTFILES/kitty/ssh.conf"
  dst="$HOME/.config/kitty/ssh.conf"
  [ -f "$src" ] || return 0

  if [ ! -L "$dst" ] || [ "$(readlink "$dst")" != "$src" ]; then
    ensure_symlink "$src" "$dst" 2>/dev/null || true
  fi

  if [ -f "$dst" ] && grep -qE '^[[:space:]]*copy_kitten([[:space:]]|$)' "$dst" 2>/dev/null; then
    log "warning: $dst still has obsolete copy_kitten — git pull dotfiles and re-run install.sh" >&2
  fi
}
