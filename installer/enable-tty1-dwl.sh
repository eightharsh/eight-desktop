#!/usr/bin/env bash
set -euo pipefail

source "$(dirname -- "${BASH_SOURCE[0]}")/lib/common.sh"
if (($# != 1)); then
    printf '%s\n' 'Usage: enable-tty1-dwl.sh NAME (the host profile hosts/NAME.toml)' >&2
    exit 2
fi
load_host_profile "$1"
"$repo/installer/preflight.sh" "$HOST_NAME"
login_shell=$(getent passwd "$(id -un)" | cut -d: -f7)
[[ ${login_shell##*/} == bash ]] || {
    printf '%s\n' 'The TTY1 hook requires a Bash login shell.' >&2
    exit 1
}
[[ -x $HOME/.local/bin/dwl-session ]] || {
    printf '%s\n' 'Install the Eight session launcher first.' >&2
    exit 1
}

profile=$HOME/.bash_profile
for file in "$HOME/.bash_profile" "$HOME/.bash_login" "$HOME/.profile"; do
    if [[ -r $file ]]; then
        profile=$file
        break
    fi
done
hook=${XDG_CONFIG_HOME:-$HOME/.config}/shell/dwl-tty1.sh
source_line='if [[ -r "${XDG_CONFIG_HOME:-$HOME/.config}/shell/dwl-tty1.sh" ]]; then source "${XDG_CONFIG_HOME:-$HOME/.config}/shell/dwl-tty1.sh"; fi'
[[ ! -L $profile && ! -L $hook ]] || {
    printf '%s\n' 'Refusing to change a symlinked profile or hook.' >&2
    exit 1
}
# An earlier version of the hook (its first line is the same) is replaced;
# a different file there is someone else's and is left alone.
replace_hook=0
if [[ -e $hook ]] && ! cmp -s "$repo/installer/dwl-tty1.sh" "$hook"; then
    if [[ $(head -n 1 "$hook") == "$(head -n 1 "$repo/installer/dwl-tty1.sh")" ]]; then
        replace_hook=1
    else
        printf 'Refusing to replace %s: it is not the hook this installer writes.\n' "$hook" >&2
        exit 1
    fi
fi

temp_profile=
temp_hook=
trap '[[ -z $temp_profile ]] || rm -f -- "$temp_profile"; [[ -z $temp_hook ]] || rm -f -- "$temp_hook"' EXIT
if [[ ! -e $profile ]] || ! grep -Fxq "$source_line" "$profile"; then
    temp_profile=$(mktemp "$HOME/.eight-profile.XXXXXX")
    if [[ -e $profile ]]; then
        cp -p -- "$profile" "$temp_profile"
    fi
    printf '\n# Eight TTY1 desktop launch\n%s\n' "$source_line" >>"$temp_profile"
    bash -n "$temp_profile"
fi
if [[ ! -e $hook ]] || ((replace_hook)); then
    mkdir -p -- "$(dirname -- "$hook")"
    temp_hook=$(mktemp "$(dirname -- "$hook")/.eight-hook.XXXXXX")
    install -m 644 -- "$repo/installer/dwl-tty1.sh" "$temp_hook"
    if ((replace_hook)); then mv -f -- "$temp_hook" "$hook"; temp_hook=; else ln -- "$temp_hook" "$hook"; fi
fi
if [[ -n $temp_profile ]]; then
    if [[ -e $profile ]]; then
        backup=$(mktemp "$profile.eight-backup.XXXXXX")
        cp -p -- "$profile" "$backup"
        printf 'Saved original profile at %s\n' "$backup"
    fi
    mv -T -- "$temp_profile" "$profile"
fi
printf 'TTY1 desktop hook enabled in %s\n' "$profile"
