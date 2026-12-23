[[ $- != *i* ]] && return

# options
setopt SHARE_HISTORY
setopt EXTENDED_HISTORY
setopt INC_APPEND_HISTORY
setopt HIST_IGNORE_DUPS
setopt HIST_REDUCE_BLANKS
setopt INTERACTIVE_COMMENTS
HISTFILE="$HOME/.zsh_history"
HISTSIZE=50000
SAVEHIST=50000
# snoitpo

# exports
export LANG=en_US.UTF-8
export EDITOR=nvim
# fzf colours: per-appearance symlink (-> themes/dark|light), repointed by
# appearance-sync; fzf re-reads it per launch so no shell reload is needed.
export FZF_DEFAULT_OPTS_FILE="$HOME/.config/fzf/theme"
# stropxe

# Profile-only settings (AWS profile, service addresses), written from
# dotfiles-private; never part of this repo.
[[ -r "$HOME/.config/dotfiles/env.sh" ]] && . "$HOME/.config/dotfiles/env.sh"
# Firecrawl CLI: the self-hosted server on statice unless env.sh sets another
# (the default is shared with install/lib/firecrawl.sh).
export FIRECRAWL_API_URL="${FIRECRAWL_API_URL:-http://statice:3002}"

DOTFILES="${DOTFILES:-$HOME/dotfiles}"

# fnm must use zsh output — bash env defines `alias cd=__fnmcd` which breaks tab completion
INSTALL_FNM_SHELL=zsh

# shared libs — brew before env (env calls brew_shellenv)
. "$DOTFILES/install/lib/brew.sh"
. "$DOTFILES/install/lib/env.sh"
install_env
# potssap toorhs elbats

# path/tool bootstrap — before compinit on macOS
fpath=("${HOME}/.local/share/zsh/site-functions" $fpath)
if [[ "$(uname)" == Darwin ]]; then
  brew() { brew_run "$@"; }
fi

# completion — first init for plugins that call `compdef` (bun, etc.)
setopt complete_aliases
autoload -Uz compinit && compinit -u
zstyle ':completion:*' menu select
zstyle ':completion:*' matcher-list 'm:{a-zA-Z}={A-Za-z}'
# noitelpmoc

# bun
export BUN_INSTALL="$HOME/.bun"
case ":$PATH:" in
  *":$BUN_INSTALL/bin:"*) ;;
  *) export PATH="$BUN_INSTALL/bin:$PATH" ;;
esac
# nub

# deno
export DENO_INSTALL="$HOME/.deno"
[[ -f "$DENO_INSTALL/env" ]] && . "$DENO_INSTALL/env"
# oned

# opencode
case ":$PATH:" in
  *":$HOME/.opencode/bin:"*) ;;
  *) export PATH="$HOME/.opencode/bin:$PATH" ;;
esac
# edocnepo

# local/bin
export LOCAL_HOME="$HOME/.local"
case ":$PATH:" in
  *":$LOCAL_HOME/bin:"*) ;;
  *) export PATH="$LOCAL_HOME/bin:$PATH" ;;
esac
# nib/lacol

# pnpm
export PNPM_INSTALL="$LOCAL_HOME/share/pnpm"
case ":$PATH:" in
  *":$PNPM_INSTALL/bin:"*) ;;
  *) export PATH="$PNPM_INSTALL/bin:$PATH" ;;
esac
# mpnp

# go — GOPATH/bin handled by install_env
# og

# aliases
alias grep='grep --color=auto'
alias cat='bat'
alias ls='lsd'
alias v="nvim"
alias gd="git diff"
alias gs="git status"
alias g="git"
alias ga="git add"
alias gfo="git fetch origin"
# sesaila

# rpaste: ssh with the clipboard tunnel, and kssh where kitty is installed
[[ -r "$HOME/.config/rpaste/shell.sh" ]] && . "$HOME/.config/rpaste/shell.sh"

# push local $TERM (+ foot-direct) terminfo, then ssh (foot / any non-kitten term)

assh() {
  {
    infocmp -x "$TERM" 2>/dev/null
    [[ "$TERM" != foot-direct ]] && infocmp -x foot-direct 2>/dev/null
  } | ssh "$@" "mkdir -p ~/.terminfo && tic -x -o ~/.terminfo /dev/stdin" 2>/dev/null
  ssh "$@"
}
alias fssh=assh

if command -v agent-run >/dev/null 2>&1; then
  codex()  { agent-run codex "$@" }
  claude() { agent-run claude "$@" }
  agy()    { agent-run agy "$@" }
fi
if command -v keep-awake >/dev/null 2>&1; then
  agent()  { keep-awake --label agent  -- agent  "$@" }
fi

# emacs keybinds
bindkey -e
autoload -Uz edit-command-line
zle -N edit-command-line
bindkey '^X^E' edit-command-line
# sdnibyek scame

# prompt enhancements
[[ -f "$DOTFILES/zsh-autosuggestions/zsh-autosuggestions.zsh" ]] \
  && source "$DOTFILES/zsh-autosuggestions/zsh-autosuggestions.zsh"
[[ -f "$DOTFILES/gitstatus/gitstatus.prompt.zsh" ]] \
  && source "$DOTFILES/gitstatus/gitstatus.prompt.zsh"
setopt PROMPT_SUBST
PROMPT='%B[%n %F{blue}%1~%f]${GITSTATUS_PROMPT:+ ${GITSTATUS_PROMPT}} $ %b'
if [[ -n "$SSH_CONNECTION" || -n "$SSH_CLIENT" || -n "$SSH_TTY" ]]; then
  RPROMPT='%F{yellow}%n@%m%f'
else
  RPROMPT=''
fi

# shell bootstrapping
source <(fzf --zsh)

if command -v fnm &>/dev/null; then
  path=(${path:#*fnm_multishells*})
  eval "$(fnm env --use-on-cd --version-file-strategy=recursive --shell zsh)"
fi

# gnippartstoob llehs

# re-init completion after ZLE plugins (fzf, autosuggestions, etc.)
autoload -Uz compinit && compinit -u
bindkey '^I' expand-or-complete

# zoxide after compinit — fnm uses chpwd hook (no cd alias); re-register compdef after compinit
if [[ "$CLAUDECODE" != "1" ]]; then
  eval "$(zoxide init --cmd cd zsh)"
  compdef __zoxide_z_complete cd
fi

# tm completions (dynamic — subcommands + config names)
if command -v tm >/dev/null 2>&1; then
  source <(COMPLETE=zsh tm)
fi
if command -v dm >/dev/null 2>&1; then
  source <(COMPLETE=zsh dm)
fi

# bun completions: compdef, so after the last compinit above wipes earlier ones
[ -s "$BUN_INSTALL/_bun" ] && source "$BUN_INSTALL/_bun"
# noitelpmoc lanif

# syntax-highlighting must load last (after fzf, compinit, tm, etc.)
[[ -f "$DOTFILES/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh" ]] \
  && source "$DOTFILES/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh"
ZSH_HIGHLIGHT_STYLES[path]=none
ZSH_HIGHLIGHT_STYLES[path_prefix]=none

# rpaste scopes native clipboard setup to agent-run, above.
