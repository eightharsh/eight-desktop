"""Print a Eight host profile (hosts/NAME.toml) as shell assignments.

Validates the profile and resolves "auto" hardware from the running machine:
GPU vendors from /sys/class/drm, which exist on a minimal install without
pciutils, and a laptop from a system battery.
"""

import glob
import pathlib
import re
import shlex
import sys
import tomllib

REPO = pathlib.Path(__file__).resolve().parents[2]
GPU_VENDORS = {"0x8086": "intel", "0x1002": "amd", "0x10de": "nvidia"}


def fail(message):
    sys.exit(f"Host profile: {message}")


def detect_gpus():
    found = []
    # card0, card1, ... but not connectors such as card1-HDMI-A-1
    for path in sorted(glob.glob("/sys/class/drm/card[0-9]*/device/vendor")):
        if "-" in pathlib.Path(path).parent.parent.name:
            continue
        vendor = GPU_VENDORS.get(pathlib.Path(path).read_text().strip())
        if vendor and vendor not in found:
            found.append(vendor)
    return found or ["none"]


def detect_laptop():
    # A system battery; peripherals such as mice report scope "Device".
    for supply in pathlib.Path("/sys/class/power_supply").glob("*"):
        kind = (supply / "type").read_text().strip() if (supply / "type").exists() else ""
        scope = (supply / "scope").read_text().strip() if (supply / "scope").exists() else ""
        if kind == "Battery" and scope != "Device":
            return True
    return False


def main():
    if len(sys.argv) != 2 or not re.fullmatch(r"[a-z0-9][a-z0-9-]*", sys.argv[1]):
        sys.exit("Usage: host-profile.py NAME (hosts/NAME.toml)")
    path = REPO / "hosts" / f"{sys.argv[1]}.toml"
    if not path.is_file():
        fail(f"{path} does not exist; run ./setup, which writes it (see hosts/README.md)")
    try:
        profile = tomllib.loads(path.read_text(encoding="utf-8"))
    except tomllib.TOMLDecodeError as error:
        fail(f"{path}: {error}")

    hostname = profile.get("hostname", sys.argv[1])
    if not isinstance(hostname, str) or not re.fullmatch(r"[a-z0-9][a-z0-9-]{0,62}", hostname):
        fail("hostname must be a lowercase host name")

    hardware = profile.get("hardware", {})
    gpu = hardware.get("gpu", "auto")
    gpus = [gpu] if isinstance(gpu, str) else gpu
    if not gpus or any(g not in ("auto", "intel", "amd", "nvidia", "none") for g in gpus):
        fail('hardware.gpu must be "auto", "intel", "amd", "nvidia", "none" or a list of them')
    gpus = detect_gpus() if gpus == ["auto"] else gpus
    if "auto" in gpus or ("none" in gpus and len(gpus) > 1):
        fail('hardware.gpu cannot mix "auto" or "none" with vendors')

    laptop = hardware.get("laptop", "auto")
    if laptop not in ("auto", True, False):
        fail('hardware.laptop must be "auto", true or false')
    laptop = detect_laptop() if laptop == "auto" else laptop

    values = {
        "HOST_NAME": hostname,
        "HOST_GPUS": " ".join(g for g in gpus if g != "none"),
        "HOST_LAPTOP": "1" if laptop else "0",
    }
    for name, value in values.items():
        print(f"{name}={shlex.quote(value)}")


if __name__ == "__main__":
    main()
