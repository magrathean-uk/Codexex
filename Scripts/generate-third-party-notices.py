#!/usr/bin/env python3
"""Writes the licence texts that the two apps show under About > Open-source notices.

Usage: Scripts/generate-third-party-notices.py <sentry-cocoa checkout at the pinned revision>

Run it after a change of Helper/CodexexHelper/Cargo.lock or of the Sentry pin in Package.resolved.
The crate sources must be in Cargo's cache: run `cargo fetch --locked` for the helper first.
The texts are copied from the sources of each dependency. Nothing is written by hand except the
short standard text for a crate that ships no licence file.
"""

import hashlib
import json
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
HELPER = ROOT / "Helper/CodexexHelper/Cargo.toml"
TARGETS = ("aarch64-apple-darwin", "x86_64-apple-darwin")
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


def cargo(*arguments):
    return subprocess.run(["cargo", *arguments, "--locked", "--offline", "--manifest-path", str(HELPER)],
                          check=True, capture_output=True, text=True).stdout


def shipped_crates():
    """Every crate that is linked into the helper or takes part in building it, for both Mac targets."""
    packages = {(package["name"], package["version"]): package
                for package in json.loads(cargo("metadata", "--format-version", "1"))["packages"]}
    # `cargo tree` leaves out what only the tests or an unused feature would bring in.
    names = {tuple(line.split()[:2]) for target in TARGETS
             for line in cargo("tree", "--edges", "normal,build", "--target", target, "--prefix", "none").splitlines()
             if line.strip()}
    shipped = {(name, version.removeprefix("v")) for name, version in names} - {("codexex-helper", "0.1.0")}
    return [packages[crate] for crate in sorted(shipped)]


def crate_texts(crate):
    folder = Path(crate["manifest_path"]).parent
    files = licence_files(folder)
    # A crate of a Git workspace keeps its licence at the top of the repository.
    if not files and (crate["source"] or "").startswith("git+"):
        for parent in folder.parents:
            files = licence_files(parent)
            if files or (parent / ".git").exists():
                break
    return [text_of(path) for path in files]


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


def render(title, introduction, components, footer=""):
    parts = [title, "", introduction]
    for text, names in collect(components):
        parts += ["", RULE, ", ".join(names), RULE, "", text]
    if footer:
        parts += ["", RULE, "", footer]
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
    rust, without_file = [], []
    for crate in shipped_crates():
        name = f"{crate['name']} {crate['version']}"
        texts = crate_texts(crate)
        rust.append((name, texts))
        if not texts:
            authors = ", ".join(re.sub(r"\s*<[^>]*>", "", author) for author in crate["authors"])
            without_file.append(f"{name}: {crate['license'] or 'see its repository'}"
                                + (f", by {authors}" if authors else "")
                                + (f", {crate['repository']}" if crate["repository"] else ""))

    ios = ROOT / "Sources/CodexMeteriOS/ThirdPartyNotices.txt"
    ios.write_text(render("Open-source notices",
                          "Codexex for iPhone and iPad contains the software named below. "
                          "Each part is used under the licence that follows its name.", swift))
    mac = ROOT / "Sources/CodexMeterApp/ThirdPartyNotices.txt"
    footer = ("These crates ship no licence file of their own. Their manifests name the licence; "
              "its text is the one above under the same name.\n\n" + "\n".join(without_file))
    library = subprocess.run(["rustc", "--print", "sysroot"], check=True, capture_output=True, text=True).stdout.strip()
    standard = [text_of(path) for path in sorted((Path(library) / "share/doc/rust/licenses").glob("*"))
                if path.stem in ("MIT", "Apache-2.0", "Unicode-3.0", "BSD-2-Clause", "LLVM-exception")]
    mac.write_text(render("Open-source notices",
                          "Codexex for Mac contains the software named below. Each part is used under the licence "
                          "that follows its name. The source of option-ext 0.2.0, nucleo and nucleo-matcher, which "
                          "are under the Mozilla Public License 2.0 and used unmodified, is available at "
                          "https://github.com/soc/option-ext and https://github.com/helix-editor/nucleo.",
                          swift + [("Rust standard library", standard)] + rust, footer))
    for path in (ios, mac):
        print(f"{path.relative_to(ROOT)}: {path.stat().st_size} bytes")
    print(f"{len(rust)} crates, {len(without_file)} without a licence file")


if __name__ == "__main__":
    main()
