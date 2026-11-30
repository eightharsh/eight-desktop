#!/usr/bin/env bash
set -euo pipefail

source "$(dirname -- "${BASH_SOURCE[0]}")/lib/common.sh"
if (($# != 1)); then
    printf '%s\n' 'Usage: verify.sh NAME (the host profile hosts/NAME.toml)' >&2
    exit 2
fi
load_host_profile "$1"
"$repo/installer/preflight.sh" "$HOST_NAME"

scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
prepare_configs "$scratch/config"
prepare_system "$scratch/system"
status=0

package_list=$(manifest_packages)
while IFS= read -r package; do
    if ! installed=$(pacman -Q "$package"); then
        status=1
    elif [[ $package == eight-* ]]; then
        metadata=$(recipe_metadata "$package")
        expected=$(recipe_version <<<"$metadata")
        if [[ $installed != "$package $expected" ]]; then
            printf 'Unexpected version: %s (expected %s)\n' "$installed" "$expected" >&2
            status=1
        fi
    fi
done <<<"$package_list"

while IFS= read -r package; do
    if ! pacman -Q "$package" >/dev/null; then status=1; fi
done < <(awk 'NF && $1 !~ /^#/ {print $1}' "$repo/packages/aur.txt")

while IFS=: read -r src dest; do
    if merged_config "$src" && [[ ! -L $dest ]]; then
        python3 "$repo/installer/lib/ini-settings.py" check "$scratch/config/$src" "$dest" || status=1
    elif [[ -L $dest ]] || ! cmp -s "$scratch/config/$src" "$dest"; then
        printf 'Missing or different configuration: %s\n' "$dest" >&2
        status=1
    fi
done < <(config_destinations)
while IFS=: read -r src dest _; do
    if [[ -L $dest ]] || ! cmp -s "$scratch/system/$src" "$dest"; then
        printf 'Missing or different system file: %s\n' "$dest" >&2
        status=1
    fi
done < <(system_destinations)
# The passphrase window GnuPG uses for pass must be able to start.
pinentry=$(awk '$1 == "pinentry-program" { print $2 }' "${GNUPGHOME:-$data_home/gnupg}/gpg-agent.conf" 2>/dev/null)
if [[ -n $pinentry ]]; then
    if [[ ! -x $pinentry ]]; then
        printf 'GnuPG cannot ask for passphrases: %s is missing.\n' "$pinentry" >&2
        status=1
    elif [[ $(head -c 4 "$pinentry") == $'\x7fELF' ]] && ldd "$pinentry" | grep -q 'not found'; then
        printf 'GnuPG cannot ask for passphrases: %s is missing libraries (ldd %s).\n' "$pinentry" "$pinentry" >&2
        status=1
    elif [[ $pinentry == */pinentry-wmenu ]] && ! command -v wmenu >/dev/null; then
        printf '%s\n' 'GnuPG cannot ask for passphrases: pinentry-wmenu needs wmenu.' >&2
        status=1
    fi
fi
if ! /usr/local/bin/eight-browser-policies --check >/dev/null; then status=1; fi
for browser in librewolf firefox; do
    python3 "$repo/installer/lib/browser.py" check "$browser" "$scratch/config/generated" "$repo" || status=1
done
while IFS=$'\t' read -r schema key value; do
    if ! desktop_setting_matches "$schema" "$key" "$value"; then
        printf 'GSettings %s %s is not %s.\n' "$schema" "$key" "$value" >&2
        status=1
    fi
done < "$scratch/config/generated/desktop-settings.tsv"
# smartd has nothing to watch without a SMART-capable disk (a virtual
# machine's disks, for example), and then exits by design.
smart_disks=$(smartctl --scan 2>/dev/null | grep -c . || true)
while IFS=: read -r unit replaces; do
    if [[ $unit == smartd.service ]] && ((smart_disks == 0)); then continue; fi
    # One-shot units such as nftables.service load their work and exit.
    if ! systemctl is-active --quiet "$unit" &&
       ! { systemctl is-enabled --quiet "$unit" &&
           [[ $(systemctl show -P Type -- "$unit") == oneshot &&
              $(systemctl show -P Result -- "$unit") == success ]]; }; then
        printf '%s is not running.\n' "$unit" >&2
        status=1
    elif [[ -n $replaces ]] && systemctl is-enabled --quiet "$replaces"; then
        printf '%s is still enabled beside %s.\n' "$replaces" "$unit" >&2
        status=1
    fi
done < <(system_services)
# GnuPG lives in $XDG_DATA_HOME/gnupg (pam_env.conf); ~/.gnupg means a tool ran
# without GNUPGHOME and started a separate, empty keyring.
if [[ $(stat -c %a "${XDG_DATA_HOME:-$HOME/.local/share}/gnupg" 2>/dev/null) != 700 ]]; then
    printf '%s\n' "GnuPG's home ${XDG_DATA_HOME:-$HOME/.local/share}/gnupg is missing or not private (700)." >&2
    status=1
fi
if [[ -e $HOME/.gnupg ]]; then
    printf '%s\n' "$HOME/.gnupg exists; GnuPG should use ${XDG_DATA_HOME:-$HOME/.local/share}/gnupg." >&2
    status=1
fi
if ! rustup which rust-analyzer >/dev/null 2>&1; then
    printf '%s\n' 'The Rust toolchain or rust-analyzer is missing.' >&2
    status=1
fi
while IFS= read -r unit; do
    if [[ $(systemctl is-enabled -- "$unit" 2>/dev/null) != masked ]]; then
        printf '%s is not masked.\n' "$unit" >&2
        status=1
    fi
done < <(system_masked)

# The console's colours and font at boot (the LUKS prompt and the login).
if [[ -f /etc/kernel/cmdline ]]; then
    if ! grep -q 'vt\.default_red=' /etc/kernel/cmdline; then
        printf '%s\n' 'The console colours are not in /etc/kernel/cmdline.' >&2
        status=1
    elif [[ $(< /proc/cmdline) != *vt.default_red=* ]]; then
        printf '%s\n' 'Restart to load the console colours (they are in /etc/kernel/cmdline).' >&2
    fi
fi
if ! grep -qx 'FONT=ter-v20n' /etc/vconsole.conf 2>/dev/null; then
    printf '%s\n' 'The console font is not ter-v20n (/etc/vconsole.conf).' >&2
    status=1
fi

# The base from eight-install, checked but not changed here.
while IFS= read -r unit; do
    if ! systemctl is-active --quiet "$unit" &&
       ! { systemctl is-enabled --quiet "$unit" && [[ $(systemctl show -P Result -- "$unit") == success ]]; }; then
        printf 'Base: %s is not running (eight-install sets it up).\n' "$unit" >&2
        status=1
    fi
done < <(base_units)
while IFS='=' read -r key value; do
    if [[ $(sysctl -n "$key" 2>/dev/null) != "$value" ]]; then
        printf 'Base: sysctl %s is not %s.\n' "$key" "$value" >&2
        status=1
    fi
done < <(base_sysctls)
while IFS= read -r param; do
    if [[ " $(< /proc/cmdline) " != *" $param"[\ =]* ]]; then
        printf 'Base: kernel parameter %s is missing.\n' "$param" >&2
        status=1
    fi
done < <(base_kernel_params)
if [[ $(lsblk -dno TYPE "$(findmnt -n -o SOURCE --mountpoint / | sed 's/\[.*//')" 2>/dev/null) != crypt ]]; then
    printf '%s\n' 'Base: / is not encrypted; eight-install puts it in LUKS2 (only a reinstall can add that).' >&2
    status=1
fi
if ! swapon --show=NAME --noheadings | grep -qx /dev/zram0; then
    printf '%s\n' 'Base: zram swap is not active.' >&2
    status=1
fi
if [[ $(base_profile) == hardened && ,$(findmnt -n -o OPTIONS /dev/shm), != *,noexec,* ]]; then
    printf '%s\n' 'Base: /dev/shm is not mounted noexec.' >&2
    status=1
fi
# The config file is root-only; wheel may read it through snapper.
if [[ $(snapper --csvout -c root get-config 2>/dev/null | grep '^TIMELINE_CREATE,') != TIMELINE_CREATE,no ]]; then
    printf '%s\n' 'Base: the snapper root config is missing or not from the Eight template.' >&2
    status=1
fi
if grep -Eq '^[^#]*pam_unix\.so.*\bnullok\b' /etc/pam.d/system-auth; then
    printf '%s\n' 'Base: /etc/pam.d/system-auth still allows empty passwords (nullok).' >&2
    status=1
fi
# Right after a boot, chrony may still be waiting for two NTS servers to
# agree; give it two minutes before calling time unsynchronized.
for _ in $(seq 40); do
    [[ $(timedatectl show -p NTPSynchronized --value) == yes ]] && break
    sleep 3
done
if [[ $(timedatectl show -p NTP --value) != yes || $(timedatectl show -p NTPSynchronized --value) != yes ]]; then
    printf '%s\n' 'Base: network time synchronization is off or not synchronized.' >&2
    status=1
fi

# A user stylesheet would override the stock Adwaita Dark widgets.
for version in 3 4; do
    if [[ -e $config_home/gtk-$version.0/gtk.css ]]; then
        printf 'Unexpected GTK stylesheet: %s\n' "$config_home/gtk-$version.0/gtk.css" >&2
        status=1
    fi
done

# The music server for rmpc, started with the session.
if ! systemctl --user is-enabled --quiet mpd.service 2>/dev/null; then
    printf '%s\n' 'mpd.service (user) is not enabled; rmpc has nothing to play through.' >&2
    status=1
fi

# Zsh is the login shell (the system stage); root keeps Bash.
if [[ $(getent passwd "$(id -un)" | cut -d : -f 7) != */zsh ]]; then
    printf '%s\n' 'The login shell is not Zsh.' >&2
    status=1
fi
if [[ $(useradd -D | sed -n 's/^SHELL=//p') != /usr/bin/zsh ]]; then
    printf '%s\n' 'New users would not get Zsh (useradd -D).' >&2
    status=1
fi

if ((status)); then exit "$status"; fi
[[ -x $HOME/.local/bin/dwl-session ]]
foot --check-config --config="$config_home/foot/foot.ini"
zsh -n "$zsh_home/.zshrc"
zsh -n "$zsh_home/.zprofile"
nvim --headless -i NONE '+lua assert(vim.g.colors_name == "eight")' +qa
for binary in dwl foot wmenu somebar wl-copy zsh nvim; do
    links=$(ldd "$(command -v "$binary")")
    if grep -q 'not found' <<<"$links"; then
        printf 'Missing shared library for %s\n%s\n' "$binary" "$links" >&2
        exit 1
    fi
done
printf '%s\n' 'Verified package versions, generated configuration, and executable linkage.'
printf '%s\n' 'Local display, input, and peripheral tests require a desktop session.'
