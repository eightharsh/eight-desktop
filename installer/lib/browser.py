#!/usr/bin/env python3
"""Eight in LibreWolf and Firefox profiles.

    browser.py apply BROWSER GENERATED_DIR REPO [--dry-run]
    browser.py check BROWSER GENERATED_DIR REPO
    browser.py policy-additions GENERATED_DIR KEEP_COOKIES OUT

BROWSER is librewolf or firefox; GENERATED_DIR is theme/generate.py's output.
apply writes the profile's user.js (pinned Betterfox, then Eight's prefs,
then ~/.config/eight/browser-overrides.js), its chrome/ styles, Dark
Reader's colours and DuckDuckGo's settings. Dark Reader keeps its colours in
the profile's extension storage, which exists only after it is installed;
DuckDuckGo keeps its settings in its own page storage. So when either is
missing or out of date, the browser runs once headless (Marionette): it
installs the extensions its policy names, and on DuckDuckGo's page saves the
settings the way DuckDuckGo's settings page does, then quits. check reports
what differs, for verify.sh.
"""
import configparser
import json
import os
import shutil
import socket
import sqlite3
import subprocess
import sys
import tempfile
import time
import urllib.parse
from pathlib import Path

HOME = Path.home()
CONFIG = Path(os.environ.get("XDG_CONFIG_HOME", HOME / ".config"))
BROWSERS = {
    "librewolf": {"roots": [CONFIG / "librewolf/librewolf", HOME / ".librewolf"], "process": "librewolf"},
    "firefox": {"roots": [CONFIG / "mozilla/firefox", HOME / ".mozilla/firefox"], "process": "firefox"},
}
# What librewolf.overrides.cfg sets for LibreWolf, for Firefox's user.js.
FIREFOX_EXTRA = {"privacy.resistFingerprinting": False, "browser.tabs.inTitlebar": 0}
DARKREADER = "addon@darkreader.org"
VIMIUM = "vimium-c@gdh1995.cn"
VIMIUM_MARK = ".eight-vimium-c.css"  # in the profile: the CSS last saved in Vimium C
DUCKDUCKGO_ORIGIN = "https+++noai.duckduckgo.com"
OVERRIDES = CONFIG / "eight/browser-overrides.js"
MARIONETTE_PORT = 2828  # the browser's default (pref marionette.port)


def say(text):
    print(text, flush=True)


def default_profile(name):
    """The profile the browser starts with, or None before its first start."""
    for root in BROWSERS[name]["roots"]:
        ini = root / "profiles.ini"
        if not ini.is_file():
            continue
        parser = configparser.ConfigParser(interpolation=None)
        parser.read(ini)
        # The install's locked default first, then the profile marked Default=1.
        paths = [parser[s]["Default"] for s in parser.sections() if s.startswith("Install") and "Default" in parser[s]]
        paths += [parser[s]["Path"] for s in parser.sections()
                  if s.startswith("Profile") and parser[s].get("Default") == "1"]
        for path in paths:
            profile = root / path if not Path(path).is_absolute() else Path(path)
            if profile.is_dir():
                return profile
    return None


def running(name):
    return subprocess.run(["pgrep", "-x", "-u", str(os.getuid()), BROWSERS[name]["process"]],
                          stdout=subprocess.DEVNULL).returncode == 0


def expected_userjs(name, generated, repo):
    parts = ["// Eight user.js: written by ./setup; edit "
             f"{OVERRIDES} for your own settings (it is added last).\n\n",
             (repo / "browser/betterfox/user.js").read_text(encoding="utf-8").rstrip() + "\n\n",
             (generated / "browser/eight.js").read_text(encoding="utf-8")]
    if name == "firefox":
        parts.append("".join(f"user_pref({json.dumps(k)}, {json.dumps(v)});\n" for k, v in FIREFOX_EXTRA.items()))
    if OVERRIDES.is_file():
        parts.append(f"\n// {OVERRIDES}\n" + OVERRIDES.read_text(encoding="utf-8"))
    return "".join(parts)


def profile_files(name, generated, repo):
    return {
        "user.js": expected_userjs(name, generated, repo),
        "chrome/userChrome.css": (generated / "browser/userChrome.css").read_text(encoding="utf-8"),
        "chrome/userContent.css": (generated / "browser/userContent.css").read_text(encoding="utf-8"),
    }


# ---------------------------------------------------------------- storage

def darkreader_state(profile):
    """Dark Reader's stored settings, or None if its storage does not exist yet."""
    db_path = profile / "storage-sync-v2.sqlite"
    if not db_path.is_file():
        return None
    with sqlite3.connect(db_path) as db:
        if not db.execute("select 1 from sqlite_master where name='storage_sync_data'").fetchone():
            return None
        row = db.execute("select data from storage_sync_data where ext_id=?", (DARKREADER,)).fetchone()
    return json.loads(row[0]) if row and row[0] else {}


def darkreader_current(profile, wanted):
    state = darkreader_state(profile)
    return (state is not None and state.get("theme") == wanted["theme"]
            and state.get("fetchNews") == wanted["fetchNews"]
            and state.get("detectDarkTheme", True) == wanted["detectDarkTheme"]
            and set(wanted["disabledFor"]) <= set(state.get("disabledFor", [])))


def write_darkreader(profile, wanted):
    db_path = profile / "storage-sync-v2.sqlite"
    with sqlite3.connect(db_path) as db:
        row = db.execute("select data from storage_sync_data where ext_id=?", (DARKREADER,)).fetchone()
        data = json.loads(row[0]) if row and row[0] else {}
        data.update({"theme": wanted["theme"], "fetchNews": wanted["fetchNews"],
                     "detectDarkTheme": wanted["detectDarkTheme"]})
        # Eight's exclusions added to yours.
        data["disabledFor"] = data.get("disabledFor", []) + [
            site for site in wanted["disabledFor"] if site not in data.get("disabledFor", [])]
        if row:
            db.execute("update storage_sync_data set data=?, sync_change_counter=sync_change_counter+1 where ext_id=?",
                       (json.dumps(data), DARKREADER))
        else:
            db.execute("insert into storage_sync_data (ext_id, data, sync_change_counter) values (?,?,1)",
                       (DARKREADER, json.dumps(data)))


def duckduckgo_storage(profile):
    return profile / "storage/default" / DUCKDUCKGO_ORIGIN / "ls/data.sqlite"


def unsnappy(data):
    """Raw snappy, as Firefox compresses localStorage values."""
    i = length = shift = 0
    while True:
        byte = data[i]
        i += 1
        length |= (byte & 0x7F) << shift
        shift += 7
        if byte < 0x80:
            break
    out = bytearray()
    while i < len(data):
        tag = data[i]
        i += 1
        kind = tag & 3
        if kind == 0:
            size = tag >> 2
            if size >= 60:
                extra = size - 59
                size = int.from_bytes(data[i:i + extra], "little")
                i += extra
            size += 1
            out += data[i:i + size]
            i += size
            continue
        if kind == 1:
            size, offset = ((tag >> 2) & 7) + 4, ((tag >> 5) << 8) | data[i]
            i += 1
        elif kind == 2:
            size, offset = (tag >> 2) + 1, int.from_bytes(data[i:i + 2], "little")
            i += 2
        else:
            size, offset = (tag >> 2) + 1, int.from_bytes(data[i:i + 4], "little")
            i += 4
        for _ in range(size):
            out.append(out[-offset])
    return bytes(out)


def duckduckgo_current(profile, settings):
    path = duckduckgo_storage(profile)
    if not path.is_file():
        return False
    with sqlite3.connect(path) as db:
        row = db.execute("select value, compression_type from data where key='duckduckgo_settings'").fetchone()
    if not row:
        return False
    stored = json.loads(unsnappy(row[0]) if row[1] else row[0])
    return all(isinstance(stored.get(k), dict) and stored[k].get("value") == v for k, v in settings.items())


# Run on DuckDuckGo's page: what its settings page stores, in localStorage
# (read first) and as cookies (its older store).
SAVE_DUCKDUCKGO = """
const settings = arguments[0];
const stored = {description: "Learn how DuckDuckGo settings are managed in " +
                "https://duckduckgo.com/duckduckgo-help-pages/settings/params/"};
for (const [key, value] of Object.entries(settings)) {
    stored[key] = {value: value};
    document.cookie = key + "=" + encodeURIComponent(value) +
        "; domain=.duckduckgo.com; path=/; max-age=157680000; secure; samesite=lax";
}
localStorage.setItem("duckduckgo_settings", JSON.stringify(stored));
return Object.keys(JSON.parse(localStorage.getItem("duckduckgo_settings"))).length;
"""


def vimium_current(profile, css):
    if profile is None:
        return False
    mark = profile / VIMIUM_MARK
    return mark.is_file() and mark.read_text(encoding="utf-8") == css


# Run on Vimium C's options page: put the CSS in its custom CSS box and press
# Save, as a person would; Vimium C compiles the CSS only when it saves it.
SAVE_VIMIUM = """
const done = arguments[arguments.length - 1], css = arguments[0];
const box = document.getElementById("userDefinedCss"), save = document.getElementById("saveOptions");
if (!box || !save) { done("failed: the options page has no custom CSS box"); return; }
// Already stored but maybe never compiled: a change makes Save available.
box.value = box.value === css ? css + String.fromCharCode(10) : css;
box.dispatchEvent(new Event("input", {bubbles: true}));
box.dispatchEvent(new Event("change", {bubbles: true}));
setTimeout(() => {
    if (save.disabled) { done("failed: Save stayed disabled"); return; }
    save.click();
    setTimeout(() => done(save.disabled ? "saved" : "failed: Save did not finish"), 1500);
}, 500);
"""


# ---------------------------------------------------------------- first run

class Marionette:
    """Just enough of Firefox's remote protocol to open a page and quit."""

    def __init__(self, port):
        for _ in range(120):
            try:
                self.sock = socket.create_connection(("127.0.0.1", port), timeout=30)
                break
            except OSError:
                time.sleep(0.5)
        else:
            raise RuntimeError("the browser did not open its remote control port")
        self.file = self.sock.makefile("rb")
        self.id = 0
        self.read()
        self.command("WebDriver:NewSession", {"capabilities": {}})

    def read(self):
        size = b""
        while not size.endswith(b":"):
            size += self.file.read(1)
        return json.loads(self.file.read(int(size[:-1])))

    def command(self, name, params):
        self.id += 1
        data = json.dumps([0, self.id, name, params]).encode()
        self.sock.sendall(str(len(data)).encode() + b":" + data)
        return self.read()


def save_vimium(remote, profile, css):
    """Vimium C's custom CSS, saved on its options page; remembered in the profile."""
    if profile is None or not (profile / "extensions" / f"{VIMIUM}.xpi").is_file():
        return
    remote.command("Marionette:SetContext", {"value": "chrome"})
    found = remote.command("WebDriver:ExecuteScript", {"script": """
        const policy = WebExtensionPolicy.getByID(arguments[0]);
        return policy ? policy.getURL("pages/options.html") : null;""", "args": [VIMIUM]})
    remote.command("Marionette:SetContext", {"value": "content"})
    url = found[3]["value"] if found[2] is None else None
    if not url:
        say("  Vimium C is not running yet; its colours follow at the next ./setup.")
        return
    remote.command("WebDriver:Navigate", {"url": url})
    time.sleep(3)
    result = remote.command("WebDriver:ExecuteAsyncScript", {"script": SAVE_VIMIUM, "args": [css]})
    if result[2] is None and result[3]["value"] == "saved":
        (profile / VIMIUM_MARK).write_text(css, encoding="utf-8")
    else:
        say(f"  Vimium C did not take its colours: {result[2] or result[3]['value']}")


SESSION_FILES = ("sessionstore.jsonlz4", "sessionstore-backups")


def keep_session(profile, saved):
    """Copy the browser's saved session (open tabs, windows, sidebar) aside, so
    the headless start cannot replace it."""
    if profile is None:
        return
    for name in SESSION_FILES:
        source = profile / name
        if source.is_dir():
            shutil.copytree(source, saved / name)
        elif source.is_file():
            shutil.copy2(source, saved / name)


def restore_session(profile, saved):
    """Put the saved session back; a new profile gets none from the headless start.
    If the browser last ended without quitting (killed, or crashed), its tabs
    are only in the recovery copy; the headless start quits cleanly, after
    which that copy would be ignored, so it becomes the session to restore."""
    if profile is None:
        return
    recovery = saved / "sessionstore-backups/recovery.jsonlz4"
    if not (saved / "sessionstore.jsonlz4").exists() and recovery.is_file():
        shutil.copy2(recovery, saved / "sessionstore.jsonlz4")
    for name in SESSION_FILES:
        target = profile / name
        if target.is_dir():
            shutil.rmtree(target)
        elif target.exists():
            target.unlink()
        if (saved / name).is_dir():
            shutil.copytree(saved / name, target)
        elif (saved / name).is_file():
            shutil.copy2(saved / name, target)


def first_run(name, home_url, settings, vimium_css, extensions):
    """Start the browser headless so it makes its profile and installs the
    extensions its policy names; on DuckDuckGo's page, save its settings.
    The session the browser saves on quitting is the headless one, so the
    one from before is put back."""
    with tempfile.TemporaryDirectory() as saved:
        keep_session(default_profile(name), Path(saved))
        start_headless(name, home_url, settings, vimium_css, extensions)
        restore_session(default_profile(name), Path(saved))


def start_headless(name, home_url, settings, vimium_css, extensions):
    say(f"Starting {name} once, headless, to set up its profile (extensions and DuckDuckGo's storage)")
    with socket.socket() as probe:
        if probe.connect_ex(("127.0.0.1", MARIONETTE_PORT)) == 0:
            say(f"  Port {MARIONETTE_PORT} is in use by another browser under remote control; skipped.")
            return
    # System access lets the remote side find an extension's own pages.
    process = subprocess.Popen([name, "--headless", "--marionette"],
                               env={**os.environ, "MOZ_REMOTE_ALLOW_SYSTEM_ACCESS": "1"},
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        remote = Marionette(MARIONETTE_PORT)
        remote.command("WebDriver:Navigate", {"url": home_url})
        saved = remote.command("WebDriver:ExecuteScript", {"script": SAVE_DUCKDUCKGO, "args": [settings]})
        if saved[2] is not None:
            say(f"  DuckDuckGo did not take its settings: {saved[2]}")
        deadline = time.time() + 90
        while time.time() < deadline:
            profile = default_profile(name)
            if profile and all((profile / "extensions" / f"{e}.xpi").is_file() for e in extensions) \
                    and darkreader_state(profile) is not None:
                break
            time.sleep(2)
        if not vimium_current(default_profile(name), vimium_css):
            save_vimium(remote, default_profile(name), vimium_css)
        time.sleep(3)
        remote.command("Marionette:Quit", {"flags": ["eAttemptQuit"]})
        process.wait(timeout=60)
    except Exception as error:  # the profile is still set up as far as it got
        say(f"  The headless start did not finish: {error}")
        process.terminate()
        try:
            process.wait(timeout=30)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()


# ---------------------------------------------------------------- commands

def apply(name, generated, repo, dry_run):
    if shutil.which(name) is None:
        return 0
    ddg = json.loads((generated / "browser/duckduckgo.json").read_text())
    darkreader = json.loads((generated / "browser/darkreader.json").read_text())
    if running(name):
        say(f"{name} is open: close it and run ./setup again to update its profile (skipped).")
        return 0
    profile = default_profile(name)
    vimium_css = (generated / "browser/vimium-c.css").read_text(encoding="utf-8")
    extensions = sorted(json.loads((generated / "browser/policies.json").read_text())["ExtensionSettings"])
    # Extensions install when the browser starts: one the policy names but the
    # profile lacks (added since its last start) needs a start too.
    needs_run = (profile is None or darkreader_state(profile) is None
                 or any(not (profile / "extensions" / f"{e}.xpi").is_file() for e in extensions)
                 or not duckduckgo_current(profile, ddg["settings"]) or not vimium_current(profile, vimium_css))
    if needs_run:
        if dry_run:
            say(f"Set up: {name} profile, extensions and DuckDuckGo settings (one headless start)")
        else:
            first_run(name, ddg["home"], ddg["settings"], vimium_css, extensions)
            profile = default_profile(name)
    if profile is None:
        if not dry_run:
            say(f"{name} made no profile; start it once, then run ./setup again.")
        return 0
    for rel, text in profile_files(name, generated, repo).items():
        target = profile / rel
        if target.is_file() and target.read_text(encoding="utf-8") == text:
            say(f"Already configured: {target}")
            continue
        say(f"Write: {target}")
        if not dry_run:
            target.parent.mkdir(parents=True, exist_ok=True)
            temporary = target.with_name(f".{target.name}.eight")
            temporary.write_text(text, encoding="utf-8")
            temporary.replace(target)
    if darkreader_current(profile, darkreader):
        say(f"Already set: Dark Reader colours ({name})")
    elif darkreader_state(profile) is None:
        say(f"Not yet possible: Dark Reader colours ({name}); its storage appears after the first start. "
            "Run ./setup again, or import ~/.local/share/eight/darkreader-eight.json in Dark Reader.")
    else:
        say(f"Set: Dark Reader colours ({name})")
        if not dry_run:
            write_darkreader(profile, darkreader)
    if vimium_current(profile, vimium_css):
        say(f"Already set: Vimium C colours ({name})")
    elif not dry_run:
        say(f"Not set: Vimium C colours ({name}); ./setup tries again next time.")
    if duckduckgo_current(profile, ddg["settings"]):
        say(f"Already set: DuckDuckGo settings ({name})")
    elif not dry_run:
        say(f"Not set: DuckDuckGo settings ({name}); searches carry them in the address meanwhile, "
            "and ./setup tries again next time.")
    return 0


def check(name, generated, repo):
    if shutil.which(name) is None:
        return 0
    profile = default_profile(name)
    if profile is None:
        print(f"{name}: no profile yet; run ./setup.", file=sys.stderr)
        return 1
    status = 0
    for rel, text in profile_files(name, generated, repo).items():
        target = profile / rel
        if not target.is_file() or target.read_text(encoding="utf-8") != text:
            print(f"{name}: {target} is missing or differs; run ./setup.", file=sys.stderr)
            status = 1
    wanted = json.loads((generated / "browser/policies.json").read_text())["ExtensionSettings"]
    for extension in sorted(wanted):
        if not (profile / "extensions" / f"{extension}.xpi").is_file():
            print(f"{name}: extension {extension} is not installed.", file=sys.stderr)
            status = 1
    if not darkreader_current(profile, json.loads((generated / "browser/darkreader.json").read_text())):
        print(f"{name}: Dark Reader does not have the Eight colours; run ./setup with {name} closed.", file=sys.stderr)
        status = 1
    if not vimium_current(profile, (generated / "browser/vimium-c.css").read_text(encoding="utf-8")):
        print(f"{name}: Vimium C does not have the Eight colours; run ./setup with {name} closed.", file=sys.stderr)
        status = 1
    if not duckduckgo_current(profile, json.loads((generated / "browser/duckduckgo.json").read_text())["settings"]):
        print(f"{name}: DuckDuckGo's stored settings differ; run ./setup with {name} closed.", file=sys.stderr)
        status = 1
    return status


def policy_additions(generated, keep_cookies, out):
    policies = json.loads((generated / "browser/policies.json").read_text())
    sites = [line.strip() for line in keep_cookies.read_text().splitlines()
             if line.strip() and not line.lstrip().startswith("#")]
    for site in sites:
        parsed = urllib.parse.urlsplit(site)
        if parsed.scheme not in ("http", "https") or not parsed.hostname or parsed.path not in ("", "/"):
            sys.exit(f"{keep_cookies}: not a site address: {site} (write it as https://example.com)")
    policies["Cookies"] = {"Allow": sites, "Locked": False}
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(policies, indent=2) + "\n")
    return 0


def main(argv):
    if len(argv) >= 4 and argv[0] in ("apply", "check") and argv[1] in BROWSERS:
        generated, repo = Path(argv[2]), Path(argv[3])
        if argv[0] == "apply":
            return apply(argv[1], generated, repo, "--dry-run" in argv[4:])
        return check(argv[1], generated, repo)
    if len(argv) == 4 and argv[0] == "policy-additions":
        return policy_additions(Path(argv[1]), Path(argv[2]), Path(argv[3]))
    sys.exit(__doc__)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
