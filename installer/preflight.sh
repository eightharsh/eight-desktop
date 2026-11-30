#!/usr/bin/env bash
set -euo pipefail

# With "install", also checks what a minimal Arch install must provide before
# the installer changes anything (see docs/install.md).
if [[ $# -lt 1 || $# -gt 2 || -z $1 || ( $# == 2 && $2 != install ) ]]; then
    printf 'Usage: %s EXPECTED_HOSTNAME [install]\n' "$0" >&2
    exit 2
fi

fail() { printf '%s\n' "$*" >&2; exit 1; }

[[ $EUID != 0 ]] || fail 'Run as the regular workstation user.'
[[ $(uname -m) == x86_64 ]] || fail 'Eight packages target x86_64.'
[[ -r /etc/os-release ]] || fail 'Missing OS identification.'
# shellcheck disable=SC1091
source /etc/os-release
[[ ${ID:-} == arch && -z ${IMAGE_ID:-} && ! -e /run/archiso/airootfs ]] ||
    fail 'A booted Arch installation is required.'
actual=$(< /proc/sys/kernel/hostname)
[[ $actual == "$1" ]] || fail "Expected host $1, found $actual."
[[ $(findmnt -n -o FSTYPE --mountpoint /) != overlay ]] ||
    fail 'The root filesystem is an overlay.'
for program in pacman pacman-conf makepkg sudo findmnt flock; do
    command -v "$program" >/dev/null || fail "Missing required command: $program"
done
if [[ ${2:-} == install ]]; then
    for program in git python3 curl; do
        command -v "$program" >/dev/null || fail "Missing $program: sudo pacman -S --needed git python"
    done
    [[ -r /etc/eight-base ]] ||
        fail 'This Arch was not installed with eight-install, which sets up the base Eight builds on (firewall, hardening, snapshots).'
    id -nG | tr ' ' '\n' | grep -qx wheel ||
        fail "$(id -un) is not in the wheel group; add it and allow wheel in sudoers (visudo)."
    repos=$(pacman-conf --repo-list)
    for repository in core extra; do
        grep -qx "$repository" <<<"$repos" || fail "The official [$repository] repository is not enabled in pacman.conf."
    done
    curl -fsS --max-time 15 -o /dev/null https://archlinux.org ||
        fail 'No HTTPS connection to archlinux.org; check the network and DNS.'
    # Packages, TeX Live and the local builds need about 15 GB.
    available=$(df --output=avail -BG / | tail -n 1 | tr -dc '0-9')
    ((available >= 15)) || fail "Only ${available} GB free on /; about 15 GB is needed."
fi
dbpath=$(pacman-conf DBPath)
[[ ! -e ${dbpath%/}/db.lck ]] || fail 'Pacman already has a transaction lock.'
pacman -Dk
printf 'Verified host %s, user %s, root %s\n' \
    "$actual" "$(id -un)" "$(findmnt -n -o SOURCE --mountpoint /)"
df -h / "$HOME"
