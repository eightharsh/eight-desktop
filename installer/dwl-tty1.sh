# Sourced by the Bash login profile.
if [[ -r "${XDG_CONFIG_HOME:-$HOME/.config}/shell/profile" ]]; then
    source "${XDG_CONFIG_HOME:-$HOME/.config}/shell/profile"
fi

if [[ $- == *i* && -t 0 && -t 1 && ${TERM:-} == linux &&
      -z ${SSH_CONNECTION:-}${SSH_CLIENT:-}${SSH_TTY:-}${WAYLAND_DISPLAY:-}${DISPLAY:-} &&
      $(tty) =~ ^/dev/tty[0-9]+$ &&
      -r ${XDG_CONFIG_HOME:-$HOME/.config}/shell/tty-colors.sh ]]; then
    source "${XDG_CONFIG_HOME:-$HOME/.config}/shell/tty-colors.sh"
fi

if [[ $- == *i* && -t 0 &&
      -z ${SSH_CONNECTION:-}${SSH_CLIENT:-}${SSH_TTY:-} &&
      -z ${WAYLAND_DISPLAY:-}${DISPLAY:-}${EIGHT_DWL_TTY1_ATTEMPTED:-} &&
      -x $HOME/.local/bin/dwl-session &&
      $(tty) == /dev/tty1 ]]; then
    export EIGHT_DWL_TTY1_ATTEMPTED=1
    "$HOME/.local/bin/dwl-session"
fi
