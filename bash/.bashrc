# shellcheck shell=bash
[[ $- != *i* ]] && return

# A tmux server started from a folder deleted later starts every new pane
# there, whatever -c says.
if [ ! -d "$PWD" ] || ! pwd -P >/dev/null 2>&1; then
    echo "bash: started in a folder that no longer exists, so in ~ instead. If this is a tmux pane, the tmux server's folder may be gone: tmux kill-server, then tt up." >&2
    cd ~ 2>/dev/null || true
fi

shopt -s histappend
HISTSIZE=100000
HISTFILESIZE=200000
HISTCONTROL=ignoreboth
HISTTIMEFORMAT='%F %T '

alias ls='eza'
alias ll='eza -lh'
alias la='eza -lha'
alias lt='eza --tree'
alias cat='bat'
alias lg='lazygit'

set -o vi

[ -f /usr/share/bash-completion/bash_completion ] && source /usr/share/bash-completion/bash_completion
[ -f /usr/share/fzf/key-bindings.bash ] && source /usr/share/fzf/key-bindings.bash
[ -f /usr/share/fzf/completion.bash ] && source /usr/share/fzf/completion.bash

lf() {
    local tmp dir
    tmp=$(mktemp)
    command lf -last-dir-path="$tmp" "$@"
    if [ -f "$tmp" ]; then
        dir=$(command cat "$tmp")
        rm -f "$tmp"
        [ -d "$dir" ] && [ "$dir" != "$PWD" ] && { cd "$dir" || return; }
    fi
}

eval "$(starship init bash)"

command -v mise >/dev/null && eval "$(mise activate bash)"

# zoxide last: it wraps cd, and later inits win.
eval "$(zoxide init bash)"
alias cd='z'
