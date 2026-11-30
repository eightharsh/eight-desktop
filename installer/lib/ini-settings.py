"""Check or merge required keys into an application-owned INI settings file."""

import configparser
import io
from pathlib import Path
import sys
import tempfile


def plain_keys(path):
    """Top-level key=value lines of a file without sections, such as htoprc."""
    lines = path.read_text(encoding="utf-8").splitlines() if path.exists() else []
    return lines, {
        line.split("=", 1)[0]: line.split("=", 1)[1]
        for line in lines
        if "=" in line and not line.startswith(("#", ".", "["))
    }


def plain_main(mode, required, target):
    wanted = plain_keys(required)[1]
    lines, actual = plain_keys(target)
    differences = [key for key, value in wanted.items() if actual.get(key) != value]
    if mode == "check":
        for key in differences:
            print(f"{target}: {key}", file=sys.stderr)
        sys.exit(1 if differences else 0)
    for key in differences:
        for index, line in enumerate(lines):
            if line.startswith(f"{key}="):
                lines[index] = f"{key}={wanted[key]}"
                break
        else:
            lines.append(f"{key}={wanted[key]}")
    write(target, "\n".join(lines) + "\n")


def write(target, text):
    target.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile("w", dir=target.parent, encoding="utf-8", delete=False) as temporary:
        temporary.write(text)
    Path(temporary.name).chmod(0o644)
    Path(temporary.name).replace(target)


def load(path):
    config = configparser.ConfigParser(interpolation=None, strict=False)
    config.optionxform = str
    if path.exists():
        config.read(path, encoding="utf-8")
    return config


def missing(required, actual):
    return [
        (section, key)
        for section in required.sections()
        for key, value in required[section].items()
        if not actual.has_option(section, key) or actual[section][key] != value
    ]


def main():
    if len(sys.argv) != 4 or sys.argv[1] not in ("check", "merge"):
        sys.exit("Usage: ini-settings.py check|merge REQUIRED TARGET")
    required, target = Path(sys.argv[2]), Path(sys.argv[3])
    if target.is_symlink():
        sys.exit(f"Refusing to use a symlink at {target}")
    if not any(line.startswith("[") for line in required.read_text(encoding="utf-8").splitlines()):
        plain_main(sys.argv[1], required, target)
        return
    wanted, actual = load(required), load(target)
    differences = missing(wanted, actual)
    if sys.argv[1] == "check":
        for section, key in differences:
            print(f"{target}: [{section}] {key}", file=sys.stderr)
        sys.exit(1 if differences else 0)
    for section, key in differences:
        if not actual.has_section(section):
            actual.add_section(section)
        actual[section][key] = wanted[section][key]
    text = io.StringIO()
    actual.write(text, space_around_delimiters=False)
    write(target, text.getvalue())


if __name__ == "__main__":
    main()
