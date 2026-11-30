# The programs' code

Each folder is one program, built by `./setup` into an `eight-*` package:

| Folder | Program | Original |
|---|---|---|
| `dwl/` | the window manager | dwl 0.9 |
| `foot/` | the terminal | foot 1.28.0 |
| `wmenu/` | the menus | wmenu 0.2.0 |
| `somebar/` | the bar | somebar 1.0.3 |
| `someblocks/` | the bar's status text | someblocks (a commit) |
| `wl-clipboard/` | copy and paste | wl-clipboard 2.3.0 |
| `voidlock/` | the screen locker | Eight's own code |
| `papirus-grey/` | the icon colours | built from the installed Papirus |

The code in each folder is the original release with Eight's changes
already made: read it and edit it like any code. Inside, `patches/` is the
record of those changes, one numbered patch per change with a description
at its top, and `patches/UPSTREAM` says where the original comes from.
`PKGBUILD` compiles the folder; building downloads nothing.

## Change a program

1. Edit the code, for example `src/dwl/config.def.h`.
2. Run `./setup`. It sees the code changed and rebuilds that program.
3. Record the change: `tools/patches save dwl my-change` writes
   `src/dwl/patches/NN-my-change.patch`. Write what it does and why at the
   top of that file.

`tools/patches check` shows whether each program's code is still its
original plus its patches, and lists the files that differ when not.

## Colours and fonts

They are in `theme/theme.toml` and the palette, not in the code. After
changing them, run `tools/patches theme`: it writes the values into the
code (`eight-theme.h` in dwl and wmenu, `src/eight-theme.hpp` in somebar,
`config.h` in voidlock) and updates the patch that adds them. Then
`./setup`.

## New upstream releases

`tools/patches outdated` lists the programs with a newer release.
`tools/patches upgrade NAME VERSION` downloads it and makes each patch's
change on it again. When every patch fits, the folder becomes the new
release with the same changes. When one does not, the folder stays as it
was and the tool says where to finish that change by hand; then run the
same command with `--continue`.

The originals are downloaded once into `~/.cache/eight/upstream`.

## Check before each commit

`.githooks/pre-commit` stops a commit whose code no longer matches its
patches. Turn it on once in your clone:

```sh
git config core.hooksPath .githooks
```
