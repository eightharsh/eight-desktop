#!/usr/bin/env bash
set -euo pipefail

source "$(dirname -- "${BASH_SOURCE[0]}")/lib/common.sh"

usage() {
    printf '%s\n' 'Usage: install.sh --host NAME [--stage all|packages|build|config|system|aur|recovery] [--apply] [--rebuild] [--yes]'
    printf '%s\n' 'NAME selects the host profile hosts/NAME.toml. --yes answers pacman'"'"'s confirmations (./setup uses it).'
    exit "${1:-2}"
}
fail() { printf '%s\n' "$*" >&2; exit 1; }

host=
stage=all
apply=0
rebuild=0
# pacman's own confirmation, answered for ./setup, which has already shown
# and confirmed what will change. For the local builds, --ask=4 also answers
# yes to replacing the Arch package of the same name, which each of them
# provides and replaces (wl-clipboard by eight-wl-clipboard, ...).
confirm=() replace=()
while (($#)); do
    case $1 in
        --host) (($# >= 2)) || usage; host=$2; shift ;;
        --stage) (($# >= 2)) || usage; stage=$2; shift ;;
        --apply) apply=1 ;;
        --rebuild) rebuild=1 ;;
        --yes) confirm=(--noconfirm) replace=(--ask=4) ;;
        -h|--help) usage 0 ;;
        *) usage ;;
    esac
    shift
done
[[ -n $host ]] || usage
case $stage in all|packages|build|config|system|aur|recovery) ;; *) usage ;; esac
load_host_profile "$host"
"$repo/installer/preflight.sh" "$HOST_NAME" install
printf 'Host profile %s: GPU %s, %s, root %s\n' "$host" \
    "${HOST_GPUS:-none}" "$( ((HOST_LAPTOP)) && echo laptop || echo desktop)" "${root_fs:-unknown}"

official=(python)
local_packages=()
package_list=$(manifest_packages)
while IFS= read -r package; do
    if [[ $package == eight-* ]]; then
        local_packages+=("$package")
    else
        official+=("$package")
    fi
done <<<"$package_list"

scratch=$(mktemp -d)
temporary=
trap 'if [[ -n $temporary ]]; then rm -f -- "$temporary"; fi; rm -rf -- "$scratch"' EXIT

if ((apply)); then
    mkdir -p "$state_home/eight"
    exec 9>"$state_home/eight/install.lock"
    flock -n 9 || fail 'Another Eight installation is running for this user.'
fi

install_packages() {
    printf 'Official package targets: %s\n' "${official[*]}"
    if ((apply)); then
        sudo pacman -Syu --needed "${confirm[@]}" -- "${official[@]}"
        # Listed packages already present as another package's dependency are
        # skipped above; mark them as wanted, so removing orphans
        # (pacman -Qdtq) never takes one Eight uses.
        sudo pacman -D --asexplicit --quiet -- "${official[@]}" >/dev/null
    fi
}

build_packages() {
    local package name recipe info wanted installed dependency build_dir artifact again code built
    local -a missing paths
    for package in "${local_packages[@]}"; do
        name=${package#eight-}
        recipe=$repo/src/$name
        info=$(recipe_metadata "$package")
        wanted=$(recipe_version <<<"$info")
        installed=$(pacman -Q "$package" 2>/dev/null || true)
        # What the package was last built from: the code and PKGBUILD, not
        # the patches/ record.
        code=$(code_checksum "$recipe")
        built=$state_home/eight/built/$name.sha256
        again=$rebuild
        if [[ $installed == "$package $wanted" && $rebuild == 0 ]]; then
            if [[ $(cat -- "$built" 2>/dev/null) != "$code" ]]; then
                printf 'Rebuild (its code changed): %s\n' "$installed"
                again=1
            elif "$repo/system/usr/local/bin/eight-rebuild-check" "$package" >/dev/null; then
                printf 'Already installed: %s\n' "$installed"
                continue
            else
                # The same code, but a library it uses changed under it.
                printf 'Rebuild (a library it uses changed): %s\n' "$installed"
                again=1
            fi
        fi
        if [[ -n $installed && $(vercmp "${installed#* }" "$wanted") == 1 ]]; then
            fail "Installed $installed is newer than recipe version $wanted."
        fi
        printf 'Build from source: %s %s\n' "$package" "$wanted"
        if ((!apply)); then continue; fi

        missing=()
        while IFS= read -r dependency; do
            if ! pacman -T "$dependency" >/dev/null; then missing+=("$dependency"); fi
        done < <(awk '$1=="depends" || $1=="makedepends" {print $3}' <<<"$info")
        if ((${#missing[@]})); then
            sudo pacman -Syu --needed --asdeps "${confirm[@]}" -- "${missing[@]}"
        fi

        # makepkg runs in src/<name> but builds a copy in
        # ~/.cache/eight/build/<name>, which is removed after the install
        # (kept with its logs if the build fails); nothing is written in src/.
        build_dir=$build_home/$name
        rm -rf -- "$build_dir"
        mkdir -p -- "$build_dir"
        (
            # Keep the installer lock in the parent and hide its FD from upstream tests.
            exec 9>&-
            cd "$recipe"
            export SRCDEST="$build_dir" PKGDEST="$build_dir" BUILDDIR="$build_dir" LOGDEST="$build_dir"
            # Checked one by one: errexit does not apply in a subshell tested by ||.
            makepkg --log --cleanbuild || exit
            mapfile -t paths < <(makepkg --packagelist) || exit
            for artifact in "${paths[@]}"; do
                if [[ $(pacman -Qp "$artifact") == "$package $wanted" ]]; then
                    if ((again)); then
                        sudo pacman -U "${confirm[@]}" "${replace[@]}" -- "$artifact" || exit
                    else
                        sudo pacman -U --needed "${confirm[@]}" "${replace[@]}" -- "$artifact" || exit
                    fi
                    exit
                fi
            done
            fail "No matching package artifact in $build_dir"
        ) || fail "Build of $package failed; its files and logs are in $build_dir"
        mkdir -p -- "${built%/*}"
        printf '%s\n' "$code" >"$built"
        rm -rf -- "$build_dir"
    done
    rmdir -- "$build_home" 2>/dev/null || true
    copy_sources
}

# Each program's source as Eight builds it (the patched code, its PKGBUILD
# and the patches/ record) in ~/.local/src/<name>, to read, or to rebuild
# without the repository (which ./setup removes when it is done):
#   cd ~/.local/src/dwl && BUILDDIR=/tmp/eight-build makepkg -si
# (the PKGBUILDs build outside their own folder).
# A copy is replaced only while it is still the one Eight made (.eight-source
# holds its checksum); a folder you made or changed there is left alone.
tree_checksum() {
    (cd -- "$1" && find . -name .eight-source -prune -o -type f -print0 | LC_ALL=C sort -z |
        xargs -0 sha256sum | sha256sum | cut -d ' ' -f 1)
}
copy_sources() {
    local package name dest mark wanted
    for package in "${local_packages[@]}"; do
        name=${package#eight-}
        dest=$src_home/$name
        mark=$dest/.eight-source
        wanted=$(tree_checksum "$repo/src/$name")
        if [[ -L $dest ]] || { [[ -e $dest ]] && ! { [[ -f $mark ]] && [[ $(tree_checksum "$dest") == "$(<"$mark")" ]]; }; }; then
            printf 'Kept (not the copy Eight made, or changed since): %s\n' "$dest"
            continue
        fi
        if [[ -f $mark && $(<"$mark") == "$wanted" ]]; then
            printf 'Already copied: source of %s in %s\n' "$package" "$dest"
            continue
        fi
        printf 'Copy: source of %s to %s\n' "$package" "$dest"
        if ((apply)); then
            mkdir -p -- "$src_home"
            rm -rf -- "$dest.eight-new"
            cp -a -- "$repo/src/$name" "$dest.eight-new"
            printf '%s\n' "$wanted" >"$dest.eight-new/.eight-source"
            rm -rf -- "$dest"
            mv -T -- "$dest.eight-new" "$dest"
        fi
    done
}

# One checksum for a program's code and PKGBUILD (src/<name>, without its
# patches/ record): a build is redone when it changes.
code_checksum() {
    (cd -- "$1" && find . -path ./patches -prune -o -type f -print0 | LC_ALL=C sort -z |
        xargs -0r sha256sum | sha256sum | cut -d ' ' -f 1)
}

# The console's colours and font from the start of boot, so the LUKS
# passphrase prompt and the TTY login look like the rest of Eight: the three
# vt.default_* kernel parameters in /etc/kernel/cmdline (eight-install's
# unified kernel images read it) and FONT in /etc/vconsole.conf (sd-vconsole
# puts the font in the boot image). Every other parameter and KEYMAP stay as
# they are; the boot images are rebuilt once, and re-signed by sbctl's hook.
configure_console_boot() {
    local colors current wanted vconsole=/etc/vconsole.conf font=ter-v20n rebuild=0
    colors=$(<"$scratch/system/.generated/console/vt-colors")
    if [[ -f /etc/kernel/cmdline ]]; then
        current=$(</etc/kernel/cmdline)
        wanted=$(tr -s ' \n' '\n' <<<"$current" | grep -v -E '^(vt\.default_(red|grn|blu)=|$)' | tr '\n' ' ')
        wanted="$wanted$colors"
        if [[ $current == "$wanted" ]]; then
            printf '%s\n' 'Already configured: console colours at boot (/etc/kernel/cmdline)'
        else
            printf '%s\n' 'Update: console colours at boot (/etc/kernel/cmdline)'
            if ((apply)); then
                printf '%s' "$wanted" | sudo tee /etc/kernel/cmdline >/dev/null
                rebuild=1
            fi
        fi
    else
        printf '%s\n' "Skipped: console colours at boot (no /etc/kernel/cmdline: eight-install's unified kernel images read it)"
    fi
    if [[ ! -e /usr/share/kbd/consolefonts/$font.psf.gz ]]; then
        printf 'Skipped: console font %s (terminus-font is not installed)\n' "$font"
    elif grep -qx "FONT=$font" "$vconsole" 2>/dev/null; then
        printf 'Already configured: console font %s (%s)\n' "$font" "$vconsole"
    else
        printf 'Update: console font %s (%s)\n' "$font" "$vconsole"
        if ((apply)); then
            { grep -v '^FONT=' "$vconsole" 2>/dev/null || true; printf 'FONT=%s\n' "$font"; } >"$scratch/vconsole.conf"
            sudo install -m 644 -- "$scratch/vconsole.conf" "$vconsole"
            # Not restarted now: that would resize and repaint the console
            # ./setup is drawing on. The font comes with the next boot.
            rebuild=1
        fi
    fi
    if ((rebuild)); then
        printf '%s\n' 'Rebuild: boot images (mkinitcpio -P); the console colours and font show from the next boot'
        sudo mkinitcpio -P
    fi
}

# Zsh is the login shell, for this user and for users made later (useradd's
# default); root keeps Bash, which recovery and the eight-* tools rely on.
configure_login_shell() {
    local user current default
    user=$(id -un)
    current=$(getent passwd "$user" | cut -d : -f 7)
    if [[ ${current##*/} == zsh ]]; then
        printf 'Already configured: login shell %s\n' "$current"
    else
        printf 'Update: login shell of %s, %s to /usr/bin/zsh\n' "$user" "$current"
        if ((apply)); then
            test -x /usr/bin/zsh || fail 'Install zsh (package stage) before changing the login shell.'
            sudo usermod -s /usr/bin/zsh -- "$user"
        fi
    fi
    default=$(useradd -D 2>/dev/null | sed -n 's/^SHELL=//p')
    if [[ $default == /usr/bin/zsh ]]; then
        printf '%s\n' 'Already configured: new users get Zsh (useradd -D)'
    else
        printf 'Update: new users get Zsh instead of %s (useradd -D)\n' "${default:-the default}"
        if ((apply)); then sudo useradd -D -s /usr/bin/zsh; fi
    fi
}

# Bash's files in the home folder, once Zsh is the login shell: stock copies
# (as /etc/skel has them, or with only Eight's old TTY1 lines added) are
# removed; anything else, such as the history or your own edits, is moved to
# $state_home/eight/bash-leftovers, not deleted.
clean_bash_leftovers() {
    local file name skel kept=$state_home/eight/bash-leftovers
    # The line as enable-tty1-dwl.sh once wrote it, unexpanded.
    # shellcheck disable=SC2016
    local eight_lines old_line='if [[ -r "${XDG_CONFIG_HOME:-$HOME/.config}/shell/dwl-tty1.sh" ]]; then source "${XDG_CONFIG_HOME:-$HOME/.config}/shell/dwl-tty1.sh"; fi'
    [[ $(getent passwd "$(id -un)" | cut -d : -f 7) == */zsh ]] || return 0
    eight_lines=$(printf '\n\n# Eight TTY1 desktop launch\n%s' "$old_line")
    for file in "$HOME"/.bash_profile "$HOME"/.bash_login "$HOME"/.bashrc "$HOME"/.bash_logout \
                "$HOME"/.bash_history "$HOME"/.bash_profile.eight-backup.*; do
        [[ -f $file && ! -L $file ]] || continue
        name=${file##*/}
        skel=/etc/skel/${name%%.eight-backup.*}
        if [[ -f $skel ]] && { cmp -s -- "$skel" "$file" ||
                               [[ $(<"$file") == "$(<"$skel")$eight_lines" ]]; }; then
            printf 'Remove (Bash, not used with Zsh): %s\n' "$file"
            if ((apply)); then rm -f -- "$file"; fi
        else
            printf 'Move (Bash, not used with Zsh): %s to %s\n' "$file" "$kept"
            if ((apply)); then
                mkdir -p -- "$kept" && chmod 700 -- "$kept"
                mv --backup=numbered -- "$file" "$kept/$name"
            fi
        fi
    done
}

deploy_configs() {
    local src dest mode
    if ! command -v python3 >/dev/null && ((!apply)); then
        printf '%s\n' 'Config preview requires Python from the package stage.'
        config_destinations
        return
    fi
    prepare_configs "$scratch/config"
    if ((apply)); then
        test -x /usr/bin/zsh || fail 'Install zsh (package stage) before the foot configuration.'
        foot --check-config --config="$scratch/config/.config/foot/foot.ini"
    fi
    # GnuPG's home is moved to $XDG_DATA_HOME/gnupg (pam_env.conf); GnuPG
    # creates only its default ~/.gnupg itself, so this one is made here,
    # private as GnuPG requires, before anything (paru importing a key) uses it.
    if [[ -d $data_home/gnupg ]]; then
        printf '%s\n' "Already created: $data_home/gnupg"
    else
        printf '%s\n' "Create: $data_home/gnupg"
        if ((apply)); then install -d -m 700 -- "$data_home/gnupg"; fi
    fi
    while IFS=: read -r src dest; do
        if merged_config "$src" && [[ ! -L $dest ]]; then continue; fi
        if [[ -L $dest ]] || { [[ -e $dest ]] && ! cmp -s "$scratch/config/$src" "$dest" &&
                                ! unchanged_since_install "$config_record" "$dest"; }; then
            fail "Configuration conflict at $dest: it differs from what Eight installed. Back up and review it before retrying."
        fi
    done < <(config_destinations)
    while IFS=: read -r src dest; do
        if [[ -e $dest ]] && merged_config "$src"; then
            if python3 "$repo/installer/lib/ini-settings.py" check "$scratch/config/$src" "$dest" 2>/dev/null; then
                printf 'Already configured: %s\n' "$dest"
            else
                printf 'Merge settings: %s\n' "$dest"
                if ((apply)); then python3 "$repo/installer/lib/ini-settings.py" merge "$scratch/config/$src" "$dest"; fi
            fi
            continue
        fi
        if [[ -e $dest ]] && cmp -s "$scratch/config/$src" "$dest"; then
            printf 'Already configured: %s\n' "$dest"
            if ((apply)) && [[ -z $(recorded "$config_record" "$dest") ]]; then record "$config_record" "$dest"; fi
            continue
        fi
        # Present but different: unchanged since Eight wrote it (checked above).
        if [[ -e $dest ]]; then printf 'Update: %s\n' "$dest"; else printf 'Create: %s\n' "$dest"; fi
        if ((!apply)); then continue; fi
        # Commands (.local/bin, nsxiv's hooks) keep their executable bit from home/.
        mode=644
        if [[ -x $scratch/config/$src ]]; then mode=755; fi
        mkdir -p -- "$(dirname -- "$dest")"
        temporary=$(mktemp "$(dirname -- "$dest")/.eight.XXXXXX")
        install -m "$mode" -- "$scratch/config/$src" "$temporary"
        if [[ -e $dest ]]; then
            mv -f -- "$temporary" "$dest"
        else
            ln -- "$temporary" "$dest"
            rm -- "$temporary"
        fi
        temporary=
        record "$config_record" "$dest"
    done < <(config_destinations)
    # Files Eight installed that the repository no longer has (a renamed
    # or retired command): removed if unchanged since, kept if you changed them.
    local wanted recorded_path
    wanted=$(config_destinations | cut -d : -f 2-)
    while IFS=$'\t' read -r _ recorded_path; do
        if [[ -z $recorded_path ]] || grep -qxF -- "$recorded_path" <<<"$wanted"; then continue; fi
        if [[ ! -e $recorded_path ]]; then
            if ((apply)); then forget_record "$config_record" "$recorded_path"; fi
        elif unchanged_since_install "$config_record" "$recorded_path"; then
            printf 'Remove (no longer part of Eight): %s\n' "$recorded_path"
            if ((apply)); then
                rm -f -- "$recorded_path" && forget_record "$config_record" "$recorded_path"
                # Its folder too, when that leaves it empty (a theme's folder).
                rmdir -p --ignore-fail-on-non-empty -- "${recorded_path%/*}" 2>/dev/null || true
            fi
        else
            printf 'Kept (changed by you, no longer part of Eight): %s\n' "$recorded_path"
        fi
    done < <(cat -- "$config_record" 2>/dev/null)
    # The default wallpaper: added when missing, and chosen when none is.
    local wallpapers=${XDG_DATA_HOME:-$HOME/.local/share}/eight/wallpapers default=mount-desert.jpg
    if ((apply)); then mkdir -p -- "$wallpapers"; fi
    if [[ ! -e $wallpapers/$default ]]; then
        printf 'Create: %s\n' "$wallpapers/$default"
        if ((apply)); then install -m 644 -- "$repo/assets/wallpapers/$default" "$wallpapers/$default"; fi
    fi
    if [[ ! -e $wallpapers/current && ! -L $wallpapers/current ]]; then
        printf 'Set: wallpaper to %s\n' "$default"
        if ((apply)); then ln -s -- "$default" "$wallpapers/current"; fi
    fi
    # Rust: the stable toolchain and rust-analyzer through rustup.
    if ! rustup which rust-analyzer >/dev/null 2>&1; then
        printf '%s\n' 'Install: Rust stable toolchain and rust-analyzer'
        if ((apply)); then
            rustup default stable
            rustup component add rust-analyzer
        fi
    else
        printf 'Already installed: Rust %s\n' "$(rustc --version | cut -d ' ' -f 2)"
    fi
    # Dark mode, icons and fonts for libadwaita, browsers and the portal.
    while IFS=$'\t' read -r schema key value; do
        if desktop_setting_matches "$schema" "$key" "$value"; then
            printf 'Already set: %s %s\n' "$schema" "$key"
            continue
        fi
        printf 'Set: %s %s to %s\n' "$schema" "$key" "$value"
        if ((apply)); then gsettings set "$schema" "$key" "$value"; fi
    done < "$scratch/config/generated/desktop-settings.tsv"
    # LibreWolf, and Firefox if installed: Betterfox and Eight's prefs, the
    # chrome styles, Dark Reader's colours and DuckDuckGo's settings.
    local browser
    local -a preview=()
    if ((!apply)); then preview=(--dry-run); fi
    for browser in librewolf firefox; do
        python3 "$repo/installer/lib/browser.py" apply "$browser" "$scratch/config/generated" "$repo" "${preview[@]}"
    done
    configure_music
    clean_bash_leftovers
}

# Music: ~/Music for the songs, mpd's folder in ~/.local/state, and mpd's own
# user service, which starts with your session (rmpc connects to it).
configure_music() {
    local dir
    for dir in "$HOME/Music" "$state_home/mpd/playlists"; do
        if [[ -d $dir ]]; then
            printf 'Already created: %s\n' "$dir"
        else
            printf 'Create: %s\n' "$dir"
            if ((apply)); then mkdir -p -- "$dir"; fi
        fi
    done
    if systemctl --user is-enabled --quiet mpd.service 2>/dev/null; then
        printf '%s\n' 'Already enabled: mpd.service (user)'
    else
        printf '%s\n' 'Enable: mpd.service (user)'
        if ((apply)); then systemctl --user enable --now mpd.service; fi
    fi
}

deploy_system() {
    local src dst unit replaces mode
    prepare_system "$scratch/system"
    while IFS=: read -r src dst unit; do
        # These files are world-readable; only the install needs root.
        if [[ -L $dst ]]; then
            fail "System file conflict at $dst. Back up and review it before retrying."
        elif [[ -e $dst ]] && cmp -s "$scratch/system/$src" "$dst"; then
            printf 'Already configured: %s\n' "$dst"
            if ((apply)) && [[ -z $(recorded "$system_record" "$dst") ]]; then record "$system_record" "$dst" sudo; fi
            continue
        elif [[ -e $dst ]] && unchanged_since_install "$system_record" "$dst"; then
            printf 'Update: %s\n' "$dst"
        elif [[ -e $dst ]] && package_default "$dst"; then
            # An untouched package default; the package keeps its own copy.
            printf 'Replace package default: %s\n' "$dst"
        elif [[ -e $dst ]]; then
            fail "System file conflict at $dst. Back up and review it before retrying."
        else
            printf 'Create: %s\n' "$dst"
        fi
        if ((!apply)); then continue; fi
        mode=644
        if [[ $dst == /usr/local/bin/* ]]; then mode=755; fi
        sudo install -D -m "$mode" -- "$scratch/system/$src" "$dst"
        record "$system_record" "$dst" sudo
        if [[ -n $unit ]]; then sudo systemctl try-reload-or-restart -- "$unit"; fi
    done < <(system_destinations)
    # System files Eight installed that the repository no longer has (a
    # renamed or retired command or hook): removed if unchanged since.
    local wanted recorded_path
    wanted=$(system_destinations | cut -d : -f 2)
    while IFS=$'\t' read -r _ recorded_path; do
        if [[ -z $recorded_path ]] || grep -qxF -- "$recorded_path" <<<"$wanted"; then continue; fi
        if [[ ! -e $recorded_path ]]; then
            if ((apply)); then forget_record "$system_record" "$recorded_path" sudo; fi
        elif unchanged_since_install "$system_record" "$recorded_path"; then
            printf 'Remove (no longer part of Eight): %s\n' "$recorded_path"
            if ((apply)); then
                sudo rm -f -- "$recorded_path"
                sudo rmdir --ignore-fail-on-non-empty -- "${recorded_path%/*}" 2>/dev/null || true
                forget_record "$system_record" "$recorded_path" sudo
            fi
        else
            printf 'Kept (changed, no longer part of Eight): %s\n' "$recorded_path"
        fi
    done < <(cat -- "$system_record" 2>/dev/null)
    configure_console_boot
    configure_login_shell
    # Each installed browser's own policies with Eight's, merged again here
    # and by a pacman hook after every browser update.
    if ((apply)); then
        sudo /usr/local/bin/eight-browser-policies
    elif [[ -x /usr/local/bin/eight-browser-policies ]] &&
         ! /usr/local/bin/eight-browser-policies --check >/dev/null 2>&1; then
        printf '%s\n' 'Merge: browser policies (LibreWolf, Firefox)'
    fi
    while IFS=: read -r unit replaces; do
        if systemctl is-enabled --quiet "$unit" &&
           { [[ -z $replaces ]] || ! systemctl is-enabled --quiet "$replaces"; }; then
            printf 'Already enabled: %s\n' "$unit"
            continue
        fi
        printf 'Enable: %s%s\n' "$unit" "${replaces:+ (replacing $replaces)}"
        if ((apply)); then
            if [[ -n $replaces ]]; then sudo systemctl disable --now -- "$replaces"; fi
            sudo systemctl enable --now -- "$unit"
        fi
    done < <(system_services)
    while IFS= read -r unit; do
        if [[ $(systemctl is-enabled -- "$unit" 2>/dev/null) == masked ]]; then
            printf 'Already masked: %s\n' "$unit"
            continue
        fi
        printf 'Mask: %s\n' "$unit"
        if ((apply)); then sudo systemctl mask --now -- "$unit"; fi
    done < <(system_masked)
}

# AUR packages from packages/aur.txt. paru's PKGBUILD is shown before it is
# built; with --yes the caller (./setup) has already shown it, so it is built
# as cloned, and paru answers its own questions (signing keys are the ones the
# PKGBUILDs name).
install_aur() {
    local -a aur others
    mapfile -t aur < <(awk 'NF && $1 !~ /^#/ {print $1}' "$repo/packages/aur.txt")
    # Signing keys go to GnuPG's XDG home even in a login that started before
    # pam_env.conf set GNUPGHOME; otherwise gpg would create ~/.gnupg.
    export GNUPGHOME=${GNUPGHOME:-$data_home/gnupg}
    if ((apply)); then mkdir -p -- "$GNUPGHOME" && chmod 700 -- "$GNUPGHOME"; fi
    if command -v paru >/dev/null; then
        printf 'Already installed: %s\n' "$(pacman -Q paru)"
    else
        printf '%s\n' "Build paru from the AUR in $src_home/aur/paru (review its PKGBUILD)"
        if ((apply)); then
            mkdir -p -- "$src_home/aur"
            if ((${#confirm[@]})) && [[ -d $src_home/aur/paru/.git ]]; then
                :  # reviewed by the caller as it is now; not updated
            elif [[ -d $src_home/aur/paru/.git ]]; then
                git -C "$src_home/aur/paru" pull --ff-only
            else
                git clone https://aur.archlinux.org/paru.git "$src_home/aur/paru"
            fi
            if ((${#confirm[@]} == 0)); then ${PAGER:-less} "$src_home/aur/paru/PKGBUILD"; fi
            # Not makepkg -si: makepkg runs pacman through `sudo -k`, which
            # ignores the sudo session and asks for the password again. Its
            # dependencies and the package go through pacman here, as in the
            # build stage.
            (
                cd "$src_home/aur/paru" || exit
                local -a needed=()
                while IFS= read -r dependency; do
                    pacman -T "$dependency" >/dev/null || needed+=("$dependency")
                done < <(makepkg --printsrcinfo | awk '$1 == "depends" || $1 == "makedepends" { print $3 }')
                if ((${#needed[@]})); then sudo pacman -S --needed --asdeps "${confirm[@]}" -- "${needed[@]}" || exit; fi
                mapfile -t built < <(makepkg --packagelist | grep -v -- '-debug-')
                # A package built by an earlier, interrupted run is used as is.
                local file missing_file=0
                for file in "${built[@]}"; do [[ -f $file ]] || missing_file=1; done
                if ((missing_file)); then makepkg --cleanbuild --noconfirm || exit; fi
                sudo pacman -U --needed "${confirm[@]}" -- "${built[@]}"
            ) || fail 'Building paru failed.'

        fi
    fi
    others=()
    for package in "${aur[@]}"; do
        if [[ $package != paru ]] && ! pacman -Q "$package" >/dev/null 2>&1; then others+=("$package"); fi
    done
    if ((${#others[@]} == 0)); then
        printf '%s\n' 'Already installed: AUR packages'
        return
    fi
    printf 'Install from the AUR: %s\n' "${others[*]}"
    if ((apply)); then paru -S --needed "${confirm[@]}" -- "${others[@]}"; fi
}

case $stage in
    all) install_packages; build_packages; deploy_system; deploy_configs; install_aur ;;
    packages) install_packages ;;
    aur) install_aur ;;
    build) build_packages ;;
    config) deploy_configs ;;
    system) deploy_system ;;
    recovery)
        # recovery.sh snapshots the Btrfs @ subvolume; other layouts are not supported.
        if [[ $root_fs != btrfs ]]; then
            fail "The recovery helper needs Btrfs on / (found ${root_fs:-unknown})."
        fi
        printf '%s\n' 'Install recovery helper at /usr/local/sbin/eight-recovery'
        if ((apply)); then
            dst=/usr/local/sbin/eight-recovery
            if sudo test -e "$dst" || sudo test -L "$dst"; then
                sudo test ! -L "$dst" && sudo cmp "$repo/installer/recovery.sh" "$dst" ||
                    fail "Recovery helper conflict at $dst."
            else
                sudo install -m 755 -- "$repo/installer/recovery.sh" "$dst"
            fi
        fi
        ;;
esac
if ((!apply)); then printf '%s\n' 'Dry run complete. Use --apply to make changes.'; fi
