# Eight login settings for Zsh, the login shell: the shared environment, then
# the desktop on TTY1 when ./setup turned that on (enable-tty1-dwl.sh).
if [[ -r "${XDG_CONFIG_HOME:-$HOME/.config}/shell/profile" ]]; then
    source "${XDG_CONFIG_HOME:-$HOME/.config}/shell/profile"
fi
if [[ -r "${XDG_CONFIG_HOME:-$HOME/.config}/shell/dwl-tty1.sh" ]]; then
    source "${XDG_CONFIG_HOME:-$HOME/.config}/shell/dwl-tty1.sh"
fi
