"""Print a mimeapps.list for the Eight default applications.

Run on Littleroot after installing or removing an app, review the result and
save it as home/.config/mimeapps.list:
    python3 installer/lib/generate-mimeapps.py > home/.config/mimeapps.list
"""

import configparser
import sys

APPS = "/usr/share/applications/"


def types(desktop):
    entry = configparser.ConfigParser(interpolation=None, strict=False)
    entry.optionxform = str
    entry.read(APPS + desktop)
    return [t for t in entry.get("Desktop Entry", "MimeType", fallback="").split(";") if t]


# Earlier entries win a type that several apps declare.
order = [
    ("Folders", "pcmanfm.desktop", ["inode/directory"]),
    # LibreOffice Writer also declares plain text.
    ("Text and code", "nvim.desktop", ["text/plain"]),
    ("Images", "nsxiv.desktop", None),
    ("Documents", "org.pwmt.zathura-pdf-mupdf.desktop", None),
    ("Office: text documents", "libreoffice-writer.desktop", None),
    ("Office: spreadsheets", "libreoffice-calc.desktop", None),
    ("Office: presentations", "libreoffice-impress.desktop", None),
    ("Office: drawings", "libreoffice-draw.desktop", None),
    ("Office: formulas", "libreoffice-math.desktop", None),
    ("Office: databases", "libreoffice-base.desktop", None),
    ("Archives", "xarchiver.desktop", None),
    # XML is source to edit more often than a page to view.
    ("Text and code", "nvim.desktop", ["text/xml", "application/xml"]),
    ("Audio and video", "mpv.desktop", None),
    ("Web", "librewolf.desktop", None),
    ("Text and code", "nvim.desktop", None),
]
extra_code = [
    "text/markdown", "text/x-markdown", "text/rust", "text/x-rust", "text/x-python",
    "text/x-python3", "application/json", "application/x-yaml", "application/yaml",
    "application/toml", "text/x-log", "text/x-diff", "text/x-patch", "text/x-cmake",
    "text/x-lua", "text/x-bibtex", "text/x-readme", "application/x-desktop", "text/x-meson",
    "text/x-go", "text/javascript", "text/css", "text/x-sql", "application/x-perl",
]

assigned, groups = {}, {}
for title, app, only in order:
    for mime in only if only is not None else types(app):
        if mime not in assigned:
            assigned[mime] = app
            groups.setdefault((title, app), []).append(mime)
for mime in extra_code:
    if mime not in assigned:
        assigned[mime] = "nvim.desktop"
        groups.setdefault(("Text and code", "nvim.desktop"), []).append(mime)

lines = [
    "# Generated from the installed desktop files; regenerate with installer/lib/generate-mimeapps.py.",
    "[Default Applications]",
]
for (title, app), mimes in groups.items():
    lines.append(f"# {title}: {app.removesuffix('.desktop')}")
    lines += [f"{mime}={app}" for mime in sorted(mimes)]
sys.stdout.write("\n".join(lines) + "\n")
print(f"{len(assigned)} types", file=sys.stderr)
