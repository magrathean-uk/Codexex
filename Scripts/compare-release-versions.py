#!/usr/bin/env python3
"""Check that the Mac app, the iOS app and the widgets carry one version and build number.

Takes project.yml, then every output of `xcodebuild -showBuildSettings -json` to read together.
"""

import json
import re
import sys

TARGETS = ("CodexMeterApp", "CodexMeteriOS", "CodexMeterWidgets")
FORMATS = {
    "MARKETING_VERSION": r"[0-9]+\.[0-9]+\.[0-9]+",
    "CURRENT_PROJECT_VERSION": r"[1-9][0-9]*",
}


def fail(message):
    raise SystemExit(f"release-smoke: {message}")


def read(path):
    with open(path, encoding="utf-8") as file:
        return file.read()


spec = read(sys.argv[1])
effective = {}
for path in sys.argv[2:]:
    effective.update({row["target"]: row["buildSettings"] for row in json.loads(read(path))})

shared = {}
for key, pattern in FORMATS.items():
    # The first number in the file is the shared setting.
    found = re.search(rf"{key}: (\S+)", spec)
    if not found or not re.fullmatch(pattern, found.group(1)):
        fail(f"invalid shared {key} in project.yml")
    shared[key] = found.group(1)

for name in TARGETS:
    block = re.search(rf"(?ms)^  {name}:\n(.*?)^  \w", spec).group(1)
    for key, pattern in FORMATS.items():
        actual = effective.get(name, {}).get(key, "")
        if not re.fullmatch(pattern, actual):
            fail(f"invalid Release {key} for {name}")
        # A target without its own number uses the shared one.
        own = re.search(rf"{key}: (\S+)", block)
        expected = own.group(1) if own else shared[key]
        if expected != shared[key]:
            fail(f"project.yml gives {name} {key} {expected} but the shared setting is {shared[key]}")
        # An archive takes its numbers from the generated project, which can be older than project.yml.
        if actual != expected:
            fail(f"{name} has {key} {actual} but project.yml has {expected}; regenerate the Xcode project")

print(
    f"release-smoke: {', '.join(TARGETS)} share Release version "
    f"{shared['MARKETING_VERSION']} ({shared['CURRENT_PROJECT_VERSION']})"
)
