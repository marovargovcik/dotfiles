# shellcheck shell=bash
export EDITOR=nvim
export VISUAL=nvim
# fzf colours: catppuccin mocha (github.com/catppuccin/fzf), like foot and tmux.
# Here, not .bashrc, so fzf run by scripts (tt's pickers) gets them too.
export FZF_DEFAULT_OPTS=" \
--color=bg+:#313244,bg:#1E1E2E,spinner:#F5E0DC,hl:#F38BA8 \
--color=fg:#CDD6F4,header:#F38BA8,info:#CBA6F7,pointer:#F5E0DC \
--color=marker:#B4BEFE,fg+:#CDD6F4,prompt:#CBA6F7,hl+:#F38BA8 \
--color=selected-bg:#45475A \
--color=border:#6C7086,label:#CDD6F4"
export PATH="$HOME/.local/bin:$PATH"
export PATH="$PATH:$HOME/.local/share/coursier/bin"

command -v mise >/dev/null && eval "$(mise activate bash --shims)"

[ -f "$HOME/.config/user-dirs.dirs" ] && set -a && . "$HOME/.config/user-dirs.dirs" && set +a
[ -f "$HOME/.bashrc" ] && . "$HOME/.bashrc"

if [ -z "$WAYLAND_DISPLAY" ] && [ "$(tty)" = "/dev/tty1" ]; then
    export XDG_CURRENT_DESKTOP=sway
    export XDG_SESSION_TYPE=wayland
    exec dbus-run-session ssh-agent sway
fi
