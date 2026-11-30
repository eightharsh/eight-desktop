# Eight theme generation

The approved Instrument Graphite roles live in `instrument-graphite.staging.json`. Terminal-only ANSI extensions and their 16-slot mapping live in `theme.toml`. Generated files are rendered on demand from the templates and stay outside the Mac source tree.

Use Python 3.11 or newer. Run `./theme/generate.sh /path/to/output` to preview the diff. Add `--write` to render the files. Rendering is deterministic and writes the output by atomic replacement.

For foot 1.28.0, validate the result with `foot --check-config --config=/path/to/output/foot.ini`. The installed file is `~/.config/foot/foot.ini` on Littleroot. The theme update backs up the previous config before replacing it. A new foot window loads the theme and starts Arch’s official Zsh package. Install the programming tools before deploying this foot configuration.

The generator also emits GTK 3 and GTK 4 user CSS and settings, plus a Qt 6 palette, qt6ct configuration and a Neovim colorscheme. The GTK and Qt output paths are relative to the user config directory. The dwl session launcher sets qt6ct as the default Qt platform theme for that session. App-specific styles, including libadwaita styles, can override user theme rules.

The generator also emits `shell/tty-colors.sh`. The Zsh login hook (`~/.zprofile`) applies the same 16 ANSI colors to local Linux virtual consoles after sign-in. It skips SSH, graphical terminals, and redirected output. The login prompt itself uses the console's boot palette. [Linux console control sequences](https://man.archlinux.org/man/console_codes.4.en)

Dwl, wmenu, somebar and voidlock read their colors and fonts at build time. The generator emits them under `code/` in the output directory; `tools/patches theme` writes them into `src/` (and updates the patch that adds them), then `./setup` rebuilds the programs. Log out and back in to load the new compositor and bar.

For a local palette preview with native GTK widget geometry and Qt Fusion, run:

```sh
./theme/generate.sh /path/to/stage --native-widgets --write
```

GTK3 maps named colors and a few native widget surfaces. GTK4 maps libadwaita variables and plain GTK entry and button colors. Qt6 maps the same palette to qt6ct's Fusion roles. The qt6ct font serialization uses the full Qt6 format so weight 400 is read as regular. On Littleroot the shorter legacy form was read as weight 900.

PCManFM (GTK3) uses the generated `themes/Eight/gtk-3.0/gtk.css`, Adwaita Dark
with the Eight palette, through the `pcmanfm` wrapper's `GTK_THEME=Eight`.
