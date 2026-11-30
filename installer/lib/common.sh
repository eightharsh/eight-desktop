# Shared helpers for the Eight installer and verifier.

repo=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
config_home=${XDG_CONFIG_HOME:-$HOME/.config}
data_home=${XDG_DATA_HOME:-$HOME/.local/share}
state_home=${XDG_STATE_HOME:-$HOME/.local/state}
# A copy of each locally built program's source (copy_sources), and the AUR
# clones (aur/).
src_home=$HOME/.local/src
build_home=${XDG_CACHE_HOME:-$HOME/.cache}/eight/build
zsh_home=${ZDOTDIR:-$HOME}
manifests=(bootstrap hardware desktop integration development)
# The recovery helper needs Btrfs on /.
root_fs=$(findmnt -n -o FSTYPE --mountpoint / 2>/dev/null || true)

# Load hosts/NAME.toml into HOST_NAME, HOST_GPUS and HOST_LAPTOP. The profile
# is read with Python's tomllib (3.11+).
load_host_profile() {
    if ! python3 -c 'import tomllib' 2>/dev/null; then
        printf '%s\n' 'Python 3.11 or newer is required: sudo pacman -S --needed git python' >&2
        exit 1
    fi
    local assignments
    assignments=$(python3 "$repo/installer/lib/host-profile.py" "$1") || exit 1
    eval "$assignments"
}

manifest_packages() {
    local manifest gpu
    local -a lists=("${manifests[@]}")
    for gpu in $HOST_GPUS; do lists+=("vendor/gpu-$gpu"); done
    if [[ ${HOST_LAPTOP:-0} == 1 ]]; then lists+=(laptop); fi
    for manifest in "${lists[@]}"; do
        awk 'NF && $1 !~ /^#/ {print $1}' "$repo/packages/$manifest.txt"
    done | awk '!seen[$0]++'
}

recipe_metadata() {
    (cd "$repo/src/${1#eight-}" && makepkg --printsrcinfo)
}

recipe_version() {
    awk '$1=="pkgver" {ver=$3} $1=="pkgrel" {rel=$3}
         $1=="epoch" {epoch=$3 ":"} END {if(ver && rel) print epoch ver "-" rel; else exit 1}'
}

# Theme files the generator renders, each with its place under $HOME.
generated_destinations() {
    printf '%s\n' \
        "foot.ini:.config/foot/foot.ini" \
        "shell/tty-colors.sh:.config/shell/tty-colors.sh" \
        "mpv/eight.conf:.config/mpv/eight.conf" \
        "mpv/script-opts/osc.conf:.config/mpv/script-opts/osc.conf" \
        "zathura/zathurarc:.config/zathura/zathurarc" \
        "gtk-3.0/settings.ini:.config/gtk-3.0/settings.ini" \
        "gtk-4.0/settings.ini:.config/gtk-4.0/settings.ini" \
        "qt6ct/qt6ct.conf:.config/qt6ct/qt6ct.conf" \
        "qt6ct/colors/Eight.conf:.config/qt6ct/colors/Eight.conf" \
        "nvim/colors/eight.lua:.config/nvim/colors/eight.lua" \
        "zed/themes/eight.json:.config/zed/themes/eight.json" \
        "X11/xresources:.config/X11/xresources" \
        "X11/xresources-wallpaper:.config/X11/xresources-wallpaper" \
        "themes/Eight/gtk-3.0/gtk.css:.local/share/themes/Eight/gtk-3.0/gtk.css" \
        "gtksourceview-4/styles/eight.xml:.local/share/gtksourceview-4/styles/eight.xml" \
        "chromium-theme/manifest.json:.local/share/eight/chromium-theme/manifest.json" \
        "browser/darkreader.json:.local/share/eight/darkreader-eight.json"
}

# Stage everything the config stage installs in $1, laid out as under $HOME:
# home/ as it is, the generated theme files, and the two files that need
# this machine's paths. The generator's own output stays in $1/generated.
prepare_configs() {
    local from to
    "$repo/theme/generate.sh" "$1/generated" --stock-widgets --write >/dev/null
    cp -R -- "$repo/home/." "$1/"
    while IFS=: read -r from to; do
        mkdir -p -- "$(dirname -- "$1/$to")"
        cp -- "$1/generated/$from" "$1/$to"
    done < <(generated_destinations)
    # The Helium wrapper expands neither ~ nor variables in its flags file.
    printf -- '--load-extension=%s\n' "$data_home/eight/chromium-theme" >"$1/.config/helium-browser-flags.conf"
    # paru's CloneDir needs an absolute path.
    sed "s|= ~/|= $HOME/|" "$repo/home/.config/paru/paru.conf" >"$1/.config/paru/paru.conf"
}

# What the installer last wrote, as checksums, so a later run can tell its own
# files (updated when the repository changes them) from files you changed
# (never overwritten: a conflict to resolve).
config_record=$state_home/eight/installed-configs
system_record=/var/lib/eight/installed-system

recorded() {  # recorded RECORD PATH: the checksum written last, if any
    [[ -r $1 ]] && awk -F '\t' -v path="$2" '$2 == path { sum = $1 } END { if (sum) print sum }' "$1"
}
unchanged_since_install() {  # unchanged_since_install RECORD PATH
    local sum
    sum=$(recorded "$1" "$2") && [[ -n $sum && $(sha256sum <"$2" | cut -d ' ' -f 1) == "$sum" ]]
}
forget_record() {  # forget_record RECORD PATH [COMMAND...] (COMMAND: sudo)
    local file=$1 path=$2 lines
    shift 2
    lines=$(awk -F '\t' -v path="$path" '$2 != path' "$file")
    printf '%s\n' "$lines" | "$@" install -m 644 /dev/stdin "$file"
}
record() {  # record RECORD PATH [COMMAND...]: remember PATH as it is now (COMMAND: sudo)
    local file=$1 path=$2 lines
    shift 2
    lines=$({ [[ -r $file ]] && awk -F '\t' -v path="$path" '$2 != path' "$file"; } || true)
    lines+=${lines:+$'\n'}$(sha256sum <"$path" | cut -d ' ' -f 1)$'\t'$path
    printf '%s\n' "$lines" | "$@" install -D -m 644 /dev/stdin "$file"
}

# Applications rewrite these files, so only their listed keys are managed.
merged_config() {
    [[ $1 == .config/pcmanfm/default/pcmanfm.conf || $1 == .config/git/config ||
       $1 == .config/libfm/libfm.conf || $1 == .config/htop/htoprc ||
       $1 == .config/mimeapps.list || $1 == .config/Kvantum/kvantum.kvconfig ]]
}

# Root-owned files installed by the system stage: everything under system/,
# at the same path under /, each with the unit to reload or restart when the
# file changes, if any. The rest of /etc comes from eight-install.
system_destinations() {
    local path unit
    while IFS= read -r path; do
        case $path in
            etc/smartd.conf) unit=smartd.service ;;
            *) unit= ;;
        esac
        printf '%s:/%s:%s\n' "$path" "$path" "$unit"
    done < <({ cd "$repo/system" && repo_files; printf '%s\n' etc/eight/browser-policies.json; } | LC_ALL=C sort)
}

# The files under the current directory, as relative paths; caches left by
# running Python (__pycache__) are not part of the repository.
repo_files() {
    find . -name __pycache__ -prune -o -type f -print | sed 's|^\./||'
}

# system/ as it is, and Eight's browser policies: generated from the theme
# (search engines, extensions, filter lists) and browser/keep-cookies.txt.
prepare_system() {
    mkdir -p "$1"
    (cd "$repo/system" && repo_files) | while IFS= read -r path; do
        install -D -m "$(stat -c %a "$repo/system/$path")" -- "$repo/system/$path" "$1/$path"
    done
    "$repo/theme/generate.sh" "$1/.generated" --stock-widgets --write >/dev/null
    python3 "$repo/installer/lib/browser.py" policy-additions "$1/.generated" \
        "$repo/browser/keep-cookies.txt" "$1/etc/eight/browser-policies.json"
}

# Units enabled by the system stage, each with the unit it replaces, if any.
system_services() {
    printf '%s\n' "smartd.service:" "fwupd-refresh.timer:"
    if [[ ${HOST_LAPTOP:-0} == 1 ]]; then printf '%s\n' "power-profiles-daemon.service:"; fi
}

# What eight-install sets up, checked by verify.sh but never changed here:
# active units, and files or values that show the hardening is in place.
base_units() {
    printf '%s\n' chronyd.service nftables.service systemd-resolved.service systemd-networkd.service \
        reflector.timer paccache.timer linux-modules-cleanup.service btrfs-scrub@-.timer snapper-cleanup.timer
}
# The security profile eight-install applied: balanced, or hardened on top.
base_profile() { cat /etc/eight-profile 2>/dev/null || echo balanced; }
base_sysctls() {
    printf '%s\n' kernel.kptr_restrict=2 kernel.kexec_load_disabled=1 dev.tty.ldisc_autoload=0 \
        fs.protected_regular=2 net.ipv4.conf.all.accept_redirects=0
    if [[ $(base_profile) == hardened ]]; then
        printf '%s\n' kernel.io_uring_disabled=2 kernel.unprivileged_bpf_disabled=1 \
            net.ipv4.conf.all.rp_filter=1 net.ipv4.tcp_timestamps=0
    fi
}
base_kernel_params() {
    printf '%s\n' zswap.enabled=0
    if [[ $(base_profile) == hardened ]]; then printf '%s\n' init_on_free=1 slab_nomerge vsyscall=none; fi
}

# Units masked by the system stage. Passim shares fwupd metadata with other
# machines on the network; firmware comes only from LVFS over HTTPS.
system_masked() {
    printf '%s\n' passim.service
}

# Values in desktop-settings.tsv are GVariant text, as `gsettings get` prints them.
desktop_setting_matches() {
    [[ $(gsettings get "$1" "$2" 2>/dev/null) == "$3" ]]
}

# True when a file is still exactly as its package installed it.
package_default() {
    local owner
    owner=$(pacman -Qqo -- "$1" 2>/dev/null) || return 1
    ! pacman -Qkk -- "$owner" 2>&1 | grep -F -- "$1 (" | grep -qv 'Modification time mismatch'
}

# Every file the config stage installs, as SOURCE:DESTINATION. SOURCE is its
# path under $HOME (and in the staging directory); the XDG variables decide
# where .config and .local/share go.
home_destination() {
    case $1 in
        .config/*) printf '%s\n' "$config_home/${1#.config/}" ;;
        .local/share/*) printf '%s\n' "$data_home/${1#.local/share/}" ;;
        .zshrc | .zprofile) printf '%s\n' "$zsh_home/$1" ;;
        *) printf '%s\n' "$HOME/$1" ;;
    esac
}
config_destinations() {
    local path
    {
        (cd "$repo/home" && repo_files)
        generated_destinations | cut -d : -f 2
        printf '%s\n' .config/helium-browser-flags.conf
    } | LC_ALL=C sort | while IFS= read -r path; do
        printf '%s:%s\n' "$path" "$(home_destination "$path")"
    done
}
