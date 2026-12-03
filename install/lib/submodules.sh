# Submodule helpers — init missing only; never reset deviated (+/U) checkouts.

# Flag from `git submodule status`: - (missing), + (deviated), U (merge), space (ok).
submodule_flag() {
  path=$1
  line=$(git -C "$DOTFILES" submodule status -- "$path" 2>/dev/null) || return 1
  [ -n "$line" ] || return 1
  printf '%s' "$line" | cut -c1
}

submodule_status_reason() {
  path=$1
  flag=$(submodule_flag "$path") || {
    printf 'not registered'
    return 0
  }
  case "$flag" in
    -) printf 'not initialized' ;;
    +) printf 'checkout differs from recorded commit' ;;
    U) printf 'merge conflict' ;;
    ' ')
      if [ -d "$DOTFILES/$path/.git" ] || [ -f "$DOTFILES/$path/.git" ]; then
        if git -C "$DOTFILES/$path" diff --quiet HEAD 2>/dev/null \
            && git -C "$DOTFILES/$path" diff --cached --quiet HEAD 2>/dev/null; then
          printf 'ok'
        else
          printf 'dirty working tree'
        fi
      else
        printf 'path missing'
      fi
      ;;
    *) printf 'unknown state (%s)' "$flag" ;;
  esac
}

submodule_ready() {
  path=$1
  reason=$(submodule_status_reason "$path")
  [ "$reason" = ok ]
}

submodules_ready() {
  for path in "$@"; do
    if ! submodule_ready "$path"; then
      return 1
    fi
  done
  return 0
}

# The commit dotfiles records for a submodule (the pointer in HEAD).
submodule_recorded_commit() {
  git -C "$DOTFILES" rev-parse -q --verify "HEAD:$1" 2>/dev/null
}

# Whether that commit is on the submodule's own remote. A pointer pushed
# without its commit leaves every other machine unable to check the submodule
# out. Nothing is fetched. Prints one of:
#   published    a remote-tracking branch here contains it, or a branch or tag
#                on the remote points straight at it
#   unpublished  the remote answered and no branch or tag there has it
#   unknown      the remote couldn't be reached to ask
submodule_publish_state() {
  path=$1
  commit=$(submodule_recorded_commit "$path") || {
    printf 'unknown'
    return 0
  }
  if [ -n "$(git -C "$DOTFILES/$path" branch -r --contains "$commit" 2>/dev/null)" ]; then
    printf 'published'
    return 0
  fi
  tips=$(GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="ssh -o BatchMode=yes" \
    git -C "$DOTFILES/$path" ls-remote --heads --tags origin 2>/dev/null | cut -f1) || tips=
  # Matched with `case`, not a pipe into grep: under pipefail an early grep exit
  # on a long ref list would read as "no match".
  case "
$tips
" in
    "

") printf 'unknown' ;;
    *"
$commit
"*) printf 'published' ;;
    *) printf 'unpublished' ;;
  esac
}

# Git settings for the dotfiles checkout itself (repo-local, so nothing outside
# it changes), so a dotfiles commit and the submodule commits it points at
# travel together:
#   push.recurseSubmodules=on-demand  pushing dotfiles first pushes the submodule
#                                     commits it refers to, and stops if it can't
#   diff.submodule=log                log -p / show / diff list those commits by
#                                     subject instead of as two hashes
SUBMODULE_GIT_SETTINGS="push.recurseSubmodules=on-demand diff.submodule=log"

# $1 is one key=value from SUBMODULE_GIT_SETTINGS.
submodule_git_setting_applied() {
  [ "$(git -C "$DOTFILES" config --local --get "${1%%=*}" 2>/dev/null)" = "${1#*=}" ]
}

configure_submodule_git() {
  for setting in $SUBMODULE_GIT_SETTINGS; do
    submodule_git_setting_applied "$setting" && continue
    log "git: setting ${setting%%=*} to ${setting#*=} for this checkout"
    git -C "$DOTFILES" config --local "${setting%%=*}" "${setting#*=}"
  done
}

ensure_submodules() {
  status=$(git -C "$DOTFILES" submodule status --recursive 2>/dev/null) || return 0
  [ -n "$status" ] || return 0

  printf '%s\n' "$status" | while IFS= read -r line; do
    [ -z "$line" ] && continue

    flag=$(printf '%s' "$line" | cut -c1)
    path=$(printf '%s' "$line" | awk '{print $2}')
    [ -z "$path" ] && continue

    case "$flag" in
      -)
        log "initializing submodule $path..."
        if ! git -C "$DOTFILES" submodule update --init "$path"; then
          log "warning: failed to init submodule $path ($(submodule_status_reason "$path"))" >&2
        fi
        ;;
    esac
  done
}
