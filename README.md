# eight-desktop

eight's desktop for Arch Linux, by eightharsh: the dwl compositor with its bar and lock screen, foot and Neovim, and the Eight theme everywhere. It installs on top of an [eight-install](https://github.com/eightharsh/eight-install) base.

## Install

After the first boot of an eight-install system, as your user:

```sh
git clone https://github.com/eightharsh/eight-desktop ~/eight && ~/eight/setup
```

`./setup` checks the base, shows what it will change, then installs and verifies everything. The [install guide](docs/install.md) has the details. When it finishes it removes `~/eight`, which nothing needs afterwards (it keeps it if you changed files or have unpushed commits there); to update, run the same command again: it applies only what differs.

## Where things are

The folders mirror where their files end up, so a file's path in the repository is its path on the system.

| Folder | Installed to | What it holds |
|---|---|---|
| [`home/.config/`](home/.config) | `~/.config` | Application settings: shell, Neovim, mpv, git, mako, zed... |
| [`home/.local/bin/`](home/.local/bin) | `~/.local/bin` | Your commands: `wallpaper`, `powermenu`, `clipboard`, `play`, `screenshot`, `sandbox`, the dwl session... |
| [`home/.local/share/`](home/.local/share) | `~/.local/share` | File manager actions |
| [`home/.zshrc`](home/.zshrc) | `~/.zshrc` | Zsh |
| [`system/`](system) | `/` | Root-owned files: PAM, `pam_env.conf`, smartd |
| [`theme/`](theme) | generated into `~/.config` and `~/.local/share` | `theme.toml` (colors, fonts), the generator and its templates |
| [`browser/`](browser) | LibreWolf and Firefox profiles | Pinned Betterfox, and `keep-cookies.txt`: the sites that keep you logged in |
| [`src/`](src) | `eight-*` packages, with a copy in `~/.local/src` | The programs' code, with Eight's changes made and recorded in each `patches/`: dwl, foot, wmenu, somebar, voidlock... ([guide](src/README.md)) |
| [`packages/`](packages) | | Package lists, from the official repositories and the AUR |
| [`hosts/`](hosts) | | Per-machine profiles (graphics, laptop), written by `./setup` and kept out of git ([format](hosts/README.md)) |
| [`assets/`](assets) | | The default wallpaper, `mount-desert.jpg` (installed for you) |
| [`installer/`](installer) | | What `./setup` runs: `install.sh` (the stages), `verify.sh`, `preflight.sh`, and `lib/` |
| [`tools/`](tools) | | `patches`: keep `src/` and its patches in step; `update-betterfox.sh`: refresh the pinned Betterfox |
| [`docs/`](docs) | | The install and recovery guides |

To change a setting, edit its file under `home/` or `system/` (or `theme/theme.toml` for colors and fonts), push the change, then run the install command on the machine.

## Documentation

- [Install guide](docs/install.md) and [recovery guide](docs/recovery.md)
- [Theme generator](theme/README.md)

## Using the desktop

### Change the wallpaper

Run `wallpaper` (or press Super+W) for a thumbnail grid of the PNG and
JPEG images in `${XDG_DATA_HOME:-$HOME/.local/share}/eight/wallpapers`,
opened on the current one. Browse with the arrow keys or `h/j/k/l`, press
Enter to see an image full size, `Q` (Shift-q) to apply the selected one, or
`q` to close without changes. Numbered names such as `001.png` keep the order
predictable. The choice takes effect at once and stays for the next login (the
folder's `current` symlink). `wallpaper 002.png` sets a known file directly;
to use any other image, open it in nsxiv and press Ctrl-x then `w`.

### Boot and login screens

The disk passphrase prompt, the boot messages and the TTY login use Eight's
colours and the Terminus console font (ter-v20n) from the start of boot: the
colours are the `vt.default_*` kernel parameters in `/etc/kernel/cmdline`,
generated from `theme/theme.toml`, and the font is in `/etc/vconsole.conf`.
`./setup` updates both and rebuilds the boot images; they show from the next
boot. The login (`/etc/issue`) is one line, `EIGHT ■ host ■ tty`;
TTY1 then asks only for your password.

### Windows that stay in view

Super+Shift+T keeps a floating window above the others (a Picture-in-Picture
video, for example) and Super+S makes a window sticky, shown on every tag;
press the same key again to undo. Each tag remembers its own layout, so tag
3 can stay in monocle (Super+M) while tag 1 stays tiled (Super+T).

### Volume

Super+- and Super+= (or the volume keys, or Super + mouse wheel) change the output's volume in 5% steps up to 100% and show the level in a notification;
Super+Shift+M mutes, and the microphone-mute key mutes the microphone. `volume`
from Super+Space offers mute and a few levels.

### Record the screen or sound

Press Super+Shift+R (Ctrl+Print on a full-size keyboard, or run `record`) and
choose what to record (the whole screen, an area, or audio only) and the
sound (none, the microphone, the computer's sound, or both). The
microphone is the default input (EarPods when plugged in), the computer's
sound what the default output plays. While it records the bar shows
`● REC` (`REC paused` while paused); a short notification marks each step
(started, paused, resumed, saved), and none stays up in between. Press Super+Shift+R again to pause or
stop it, and while paused, to resume or stop (or run `record pause`,
`record resume`, `record stop`); the paused time is left out. Screen
recordings are saved as `Recordings/NNN.mp4` in your Videos folder, audio-only
ones as `Recordings/NNN.ogg` (Opus) in your Music folder.

### Clipboard

Super+V lists what you copied, pinned entries first (■), and copies the one
you pick. Super+Shift+V manages it: pin an entry so it stays, unpin or delete
one, or clear the history. The history keeps the last 200 entries
(`~/.config/cliphist/config`); pins are kept apart, in
`~/.local/share/eight/clipboard/pins`, and never dropped. Passwords copied
from `pass` never enter the history.

### The bar

Volume, network and the clock are always shown. Four more appear only when
they matter: `● REC` while recording, `Mic off` while the microphone is
muted (`REC paused` while a recording is paused), `Disk N% free` when the system disk is under 10% free, and `Bat N%`
on a laptop (`+` while charging).

### Terminal and notifications

In the terminal, Zsh suggests the rest of a command from your history in grey
(Tab or the right arrow accepts it; with no suggestion, Tab completes as usual) and colors commands as you type, unknown ones
red; `z part-of-a-folder-name` jumps to a folder you have visited (zoxide).
Super+N dismisses notifications and Super+Shift+N brings back the last one.
Super+Ctrl+N opens a new window of the focused app: another terminal, browser
window or file manager (`new-window`).

### Music

Put music in `~/Music`; mpd (the music server, started with your session)
finds it by itself. Super+Ctrl+M opens rmpc, the player, or comes back to it.
It lists songs by artist and title only, with the cover beside the queue.
Tabs: 1 Queue, 2 Artists, 3 Folders, 4 Search. `P` plays the selected folder,
artist or song now (it replaces the queue), Enter plays, `a` adds to the
queue, `p` pauses, `<` and `>` skip, `,` and `.` change the volume, `?` shows
every key.

Super+Ctrl+Shift+M opens the mini player instead: only the album cover, in a
small floating window, with the same keys for pause, skip and volume.

### Pick a colour, calculate, look up a key

- `colorpick` (Super+Shift+C): click anywhere; the pixel's colour is copied as `#rrggbb`.
- `calc` (Super+C): type `2^10*3` or `sqrt(2)*pi`; the result is copied and
  the menu stays open for the next one (`ans` is the last result).
- `keys` (Super+/): every shortcut in a list; pick one to run it. Every
  shortcut is Super (the Windows key) plus one key, none needs Fn on a 60%
  keyboard, and Alt stays with the applications.

### Switch audio output

Run `audioswitch` from wmenu or a terminal. The asterisk marks the current
default output. Select another output to make it the default for PipeWire.

### Clipboard history

Run `clipboard` from wmenu or a terminal to choose an earlier copied entry. The
selection is copied again, ready to paste. History is recorded by `cliphist`,
started with the dwl session.

### Image viewer

Open images from PCManFM-Qt, or run `nsxiv -t ~/Pictures` for the thumbnail
grid. Press Enter to switch between grid and image, `m` to mark images. Press
Ctrl-x followed by:

- `c` to copy the file paths
- `y` to copy the image itself
- `w` to set it as the wallpaper (copied into the numbered wallpapers folder)
- `o` to open its folder in PCManFM-Qt
- `d` to move it to the trash

In the grid, the action applies to all marked images.

### Play a video link

Copy a video link, open wmenu and run `play`. The video opens in mpv without a
terminal; the window appears at once while the link loads. If the clipboard
holds no link, wmenu asks for one. From a terminal, `play <link or file>`
returns immediately, so the terminal stays free.
