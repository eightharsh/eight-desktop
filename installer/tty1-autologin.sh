#!/usr/bin/env bash
# How TTY1 logs in: automatically after the disk is unlocked (on), or by
# asking only for the password of this user (off; the ArchWiki's
# "prompt only the password for a default user").
#
#   tty1-autologin.sh NAME on|off   (the host profile hosts/NAME.toml)
#
# Automatic login: the disk passphrase is the password at boot. Nothing on /
# can run before it is typed, so logging in afterwards asks for nothing the
# passphrase has not already proved. Without an encrypted / that would mean
# no password at all, so it is refused there. The lock screen, sudo and SSH
# still need the user's password. TTY2-6 keep the normal login. The change
# takes effect at the next boot; the running TTY1 login is left alone.
set -euo pipefail

source "$(dirname -- "${BASH_SOURCE[0]}")/lib/common.sh"
if (($# != 2)) || [[ $2 != on && $2 != off ]]; then
    printf '%s\n' 'Usage: tty1-autologin.sh NAME on|off (the host profile hosts/NAME.toml)' >&2
    exit 2
fi
load_host_profile "$1"
dropin=/etc/systemd/system/getty@tty1.service.d/eight.conf
# Before this file, automatic login had its own drop-in.
legacy=/etc/systemd/system/getty@tty1.service.d/autologin.conf
user=$(id -un)
[[ $user =~ ^[a-z_][a-z0-9_-]*$ ]] || {
    printf 'Unexpected user name: %s\n' "$user" >&2
    exit 1
}

# The empty ExecStart= clears the unit's own; --noreset --noclear - ${TERM}
# are the unit's own arguments.
if [[ $2 == on ]]; then
    if [[ $(lsblk -dno TYPE "$(findmnt -n -o SOURCE --mountpoint / | sed 's/\[.*//')" 2>/dev/null) != crypt ]]; then
        printf '%s\n' 'Automatic login needs an encrypted /: without it, nobody would be asked for a password.' >&2
        exit 1
    fi
    # agetty logs the user in without asking (login -f).
    wanted="[Service]
ExecStart=
ExecStart=-/usr/bin/agetty -o '-p -f -- \\\\u' --noclear --autologin $user %I \$TERM"
    done_message="Turned on: automatic login of $user on TTY1 after the disk is unlocked (from the next boot)"
    already='Already on: automatic login on TTY1'
else
    # agetty skips the user name; login asks this user's password.
    wanted="[Service]
ExecStart=
ExecStart=-/usr/bin/agetty -o '-p -- $user' --noreset --noclear --skip-login - \${TERM}"
    done_message="Turned off: automatic login on TTY1; it asks only for $user's password (from the next boot)"
    already="Already set: TTY1 asks only for $user's password"
fi

if [[ -e $dropin ]] && [[ $(<"$dropin") == "$wanted" ]] && [[ ! -e $legacy ]]; then
    printf '%s\n' "$already"
    exit 0
fi
for file in "$dropin" "$legacy"; do
    [[ ! -L $file ]] || {
        printf 'Refusing to replace a symlink at %s\n' "$file" >&2
        exit 1
    }
done
printf '%s\n' "$wanted" | sudo install -D -m 644 /dev/stdin "$dropin"
sudo rm -f -- "$legacy"
sudo systemctl daemon-reload
printf '%s\n' "$done_message"
