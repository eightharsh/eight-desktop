#!/usr/bin/env bash
# Start the desktop when you log in on TTY1: installs the hook that ~/.zprofile
# (from the config stage) sources. Removing the hook turns it off again.
set -euo pipefail

source "$(dirname -- "${BASH_SOURCE[0]}")/lib/common.sh"
if (($# != 1)); then
    printf '%s\n' 'Usage: enable-tty1-dwl.sh NAME (the host profile hosts/NAME.toml)' >&2
    exit 2
fi
load_host_profile "$1"
"$repo/installer/preflight.sh" "$HOST_NAME"
login_shell=$(getent passwd "$(id -un)" | cut -d: -f7)
[[ ${login_shell##*/} == zsh ]] || {
    printf '%s\n' 'The TTY1 hook needs Zsh as the login shell (the system stage sets it).' >&2
    exit 1
}
[[ -x $HOME/.local/bin/dwl-session ]] || {
    printf '%s\n' 'Install the Eight session launcher first.' >&2
    exit 1
}
[[ -r $zsh_home/.zprofile ]] || {
    printf '%s\n' "Install the configuration first: $zsh_home/.zprofile sources the hook." >&2
    exit 1
}

hook=$config_home/shell/dwl-tty1.sh
[[ ! -L $hook ]] || {
    printf '%s\n' 'Refusing to change a symlinked hook.' >&2
    exit 1
}
# An earlier version of the hook (its first line is one this installer wrote:
# the Bash one before Zsh, or the current one) is replaced; a different file
# there is someone else's and is left alone.
if [[ -e $hook ]] && cmp -s "$repo/installer/dwl-tty1.sh" "$hook"; then
    printf 'TTY1 desktop hook already enabled: %s\n' "$hook"
    exit 0
fi
if [[ -e $hook ]]; then
    case $(head -n 1 "$hook") in
        '# Sourced by the Bash login profile.' | "$(head -n 1 "$repo/installer/dwl-tty1.sh")") ;;
        *)
            printf 'Refusing to replace %s: it is not the hook this installer writes.\n' "$hook" >&2
            exit 1
            ;;
    esac
fi
mkdir -p -- "${hook%/*}"
temp_hook=$(mktemp "${hook%/*}/.eight-hook.XXXXXX")
trap 'rm -f -- "$temp_hook"' EXIT
install -m 644 -- "$repo/installer/dwl-tty1.sh" "$temp_hook"
zsh -n "$temp_hook"
mv -f -- "$temp_hook" "$hook"
printf 'TTY1 desktop hook enabled: %s (sourced by %s)\n' "$hook" "$zsh_home/.zprofile"
