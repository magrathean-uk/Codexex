#!/usr/bin/env python3
"""Writes the licence texts that the two apps show under About > Open-source notices.

Usage: Scripts/generate-third-party-notices.py <sentry-cocoa checkout at the pinned revision>

Run it after a change of the Sentry pin in Package.resolved.
The texts are copied from the sources of each dependency. Only the titles and the introductions
are written here.
"""

import hashlib
import json
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LICENCE_FILE = re.compile(r"^(licen[cs]e|copying|copyright|notice|unlicen[cs]e|patents|third[-_]?party)", re.I)
RULE = "=" * 78


def licence_files(folder):
    found = []
    for path in sorted(folder.iterdir()):
        if path.is_file() and LICENCE_FILE.match(path.name) and path.suffix not in (".rs", ".toml", ".json", ".hbs"):
            found.append(path)
        elif path.is_dir() and re.fullmatch(r"licen[cs]es?", path.name, re.I):
            found += [item for item in sorted(path.rglob("*")) if item.is_file()]
    return found


def text_of(path):
    text = path.read_text(encoding="utf-8", errors="replace").replace("\r\n", "\n").replace("\f", "\n")
    return "\n".join(line.rstrip() for line in text.strip("\n").split("\n"))


def collect(components):
    """Identical texts appear once, with the names of all components that carry them."""
    groups, order = {}, []
    for name, texts in components:
        for text in texts:
            key = hashlib.sha256(re.sub(r"\s+", " ", text).strip().encode()).hexdigest()
            if key not in groups:
                groups[key] = (text, [])
                order.append(key)
            if name not in groups[key][1]:
                groups[key][1].append(name)
    return [groups[key] for key in order]


def render(title, introduction, components):
    parts = [title, "", introduction]
    for text, names in collect(components):
        parts += ["", RULE, ", ".join(names), RULE, "", text]
    return "\n".join(parts) + "\n"


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    sentry = Path(sys.argv[1])
    pin = next(pin for pin in json.loads((ROOT / "Package.resolved").read_text())["pins"]
               if pin["identity"] == "sentry-cocoa")
    revision = subprocess.run(["git", "-C", str(sentry), "rev-parse", "HEAD"],
                              check=True, capture_output=True, text=True).stdout.strip()
    if revision != pin["state"]["revision"]:
        sys.exit(f"sentry-cocoa is at {revision}, but the pin is {pin['state']['revision']}")

    swift = [
        (f"sentry-cocoa {pin['state']['version']}", [text_of(path) for path in licence_files(sentry)]),
        ("magrathean-telemetry", [text_of(ROOT / "Packages/magrathean-telemetry/LICENSE")]),
        ("magrathean-stats", [text_of(ROOT / "Packages/magrathean-stats/LICENSE")]),
    ]
    for app, devices in (("CodexMeterApp", "Mac"), ("CodexMeteriOS", "iPhone and iPad")):
        path = ROOT / "Sources" / app / "ThirdPartyNotices.txt"
        path.write_text(render("Open-source notices",
                               f"Codexex for {devices} contains the software named below. "
                               "Each part is used under the licence that follows its name.", swift))
        print(f"{path.relative_to(ROOT)}: {path.stat().st_size} bytes")


if __name__ == "__main__":
    main()
