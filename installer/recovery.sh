#!/usr/bin/env bash
set -euo pipefail
umask 077

usage() {
    printf '%s\n' 'Usage: recovery.sh create | list | verify ID | rehearse ID' >&2
    exit 2
}

fail() {
    printf '%s\n' "$*" >&2
    exit 1
}

case "${1:-}" in
    create|list) [[ $# == 1 ]] || usage ;;
    verify|rehearse) [[ $# == 2 && $2 =~ ^[0-9]{8}T[0-9]{6}Z$ ]] || usage ;;
    *) usage ;;
esac
[[ $EUID == 0 ]] || fail 'Run recovery.sh with sudo.'
exec unshare --mount --propagation private /usr/bin/bash -s -- "$@" <<'RECOVERY'
set -euo pipefail
umask 077

fail() {
    printf '%s\n' "$*" >&2
    exit 1
}

action=$1
[[ $(findmnt -n -o FSTYPE,FSROOT --mountpoint /) == 'btrfs /@' ]] ||
    fail 'Expected a running Btrfs @ system.'
[[ $(findmnt -n -o FSTYPE --mountpoint /boot) == vfat ]] ||
    fail 'Expected an EFI filesystem mounted at /boot.'
root_source=$(findmnt -en -o SOURCE --mountpoint /)
root_device=${root_source%%\[*}
efi_device=$(findmnt -en -o SOURCE --mountpoint /boot)
# The disk under each, also through LUKS (root on /dev/mapper/cryptroot).
whole_disk() { lsblk -lnspo NAME,TYPE "$1" | awk '$2 == "disk" { print $1; exit }'; }
root_parent=$(whole_disk "$root_device")
efi_parent=$(whole_disk "$efi_device")
[[ -n $root_parent && $root_parent == "$efi_parent" ]] ||
    fail 'Root and EFI must belong to the same system disk.'
root_uuid=$(findmnt -n -o UUID --mountpoint /)
efi_uuid=$(findmnt -n -o UUID --mountpoint /boot)
[[ -n $root_uuid && -n $efi_uuid ]] || fail 'Could not read the filesystem UUIDs.'

mount_dir=$(mktemp -d)
workspace=
lock=
cleanup() {
    if [[ -n $workspace ]]; then
        if [[ ! -d $workspace/root ]] || btrfs subvolume delete "$workspace/root" >/dev/null; then
            rm -rf -- "$workspace"
        else
            printf 'Could not clean up temporary recovery workspace: %s\n' "$workspace" >&2
        fi
    fi
    if [[ -n $lock ]]; then rm -f -- "$lock"; fi
    if mountpoint -q "$mount_dir"; then umount "$mount_dir"; fi
    rmdir "$mount_dir"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
if [[ $action == list || $action == verify ]]; then
    mount -o ro,subvolid=5 "$root_device" "$mount_dir"
else
    mount -o subvolid=5 "$root_device" "$mount_dir"
fi
store=$mount_dir/.eight-recovery
[[ ! -L $store ]] || fail 'Recovery path is a symlink.'
if [[ $action == create ]]; then
    install -d -m 700 "$store"
fi
if [[ ! -d $store && $action == list ]]; then exit 0; fi
[[ $(stat -c '%u:%a' "$store") == '0:700' ]] ||
    fail 'Recovery directory must be root-owned with mode 700.'

verify_pair() {
    [[ ! -L $1 && -d $1/root && ! -L $1/root ]] ||
        fail 'Recovery snapshot is missing.'
    [[ $(btrfs property get -ts "$1/root" ro) == ro=true ]] ||
        fail 'Recovery snapshot is not read-only.'
    (cd "$1"; sha256sum --check SHA256SUMS)
    grep -Fxq "root_uuid=$root_uuid" "$1/filesystems"
    grep -Fxq "efi_uuid=$efi_uuid" "$1/filesystems"
    tar -tf "$1/boot.tar" >/dev/null
}

case "$action" in
    create)
        id=$(date -u +%Y%m%dT%H%M%SZ)
        [[ ! -e $store/$id ]] || fail 'A recovery point already exists for this second.'
        dbpath=$(pacman-conf DBPath)
        [[ ${dbpath%/} == /var/lib/pacman ]] || fail 'Expected the standard Pacman database path.'
        lock_path=${dbpath%/}/db.lck
        (set -o noclobber; : >"$lock_path") 2>/dev/null ||
            fail 'Pacman is busy. Retry after its current transaction finishes.'
        lock=$lock_path
        workspace=$(mktemp -d "$store/.create.XXXXXX")
        btrfs subvolume snapshot -r / "$workspace/root"
        tar --one-file-system -C /boot -cf "$workspace/boot.tar" .
        pacman -Q >"$workspace/packages.txt"
        printf 'root_uuid=%s\nefi_uuid=%s\n' "$root_uuid" "$efi_uuid" >"$workspace/filesystems"
        (cd "$workspace"; sha256sum boot.tar packages.txt filesystems > SHA256SUMS)
        verify_pair "$workspace"
        cmp "$workspace/packages.txt" <(pacman --dbpath "$workspace/root${dbpath%/}" -Q)
        mv -T -- "$workspace" "$store/$id"
        workspace=
        sync -f "$store"
        printf 'Created recovery point %s\n' "$id"
        ;;
    list)
        find "$store" -maxdepth 1 -mindepth 1 -type d -printf '%f\n' |
            awk '/^[0-9]{8}T[0-9]{6}Z$/' | sort
        ;;
    verify|rehearse)
        pair=$store/$2
        verify_pair "$pair"
        if [[ $action == rehearse ]]; then
            workspace=$(mktemp -d "$store/.rehearse.XXXXXX")
            btrfs subvolume snapshot "$pair/root" "$workspace/root"
            # The snapshot contains our transaction guard. Drop it only from the disposable clone.
            rm -f -- "$workspace/root/var/lib/pacman/db.lck"
            mkdir "$workspace/boot"
            tar -C "$workspace/boot" -xf "$pair/boot.tar"
            tar -C "$workspace/boot" -df "$pair/boot.tar"
            cmp "$pair/packages.txt" <(pacman --dbpath "$workspace/root/var/lib/pacman" -Q)
            for kernel in linux linux-lts; do
                test -s "$workspace/boot/vmlinuz-$kernel"
                test -s "$workspace/boot/initramfs-$kernel.img"
                grep -Fxql "$kernel" "$workspace/root"/usr/lib/modules/*/pkgbase
            done
            grep -Fq 'rootflags=subvol=@' "$workspace/boot"/loader/entries/*.conf
            printf '%s\n' 'Disposable root and EFI restore checked successfully.'
        fi
        printf 'Verified recovery point %s\n' "$2"
        ;;
esac
RECOVERY
