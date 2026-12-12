#!/usr/bin/env python3
"""Render the isolated KeyPin preview on macOS for local visual review."""
from itertools import product
from pathlib import Path
import argparse
import json
import plistlib
import re
import subprocess

parser = argparse.ArgumentParser()
parser.add_argument("--preview", type=Path, default=Path("build/KeyPin Preview.app"))
parser.add_argument("--output", type=Path, default=Path("build/panel-review"))
args = parser.parse_args()
contents = args.preview / "Contents"
with (contents / "Info.plist").open("rb") as info:
    assert plistlib.load(info)["CFBundleIdentifier"] == "app.keypin.preview", "Build the isolated preview first"
args.output.mkdir(parents=True, exist_ok=True)


def scenarios():
    screens = ("active", "paused", "first", "first-confirm", "settings", "about-update-ready", "many-200")
    for language, theme, screen in product(("zh-Hans", "zh-Hant", "en", "ja", "ko"), ("light", "dark"), screens):
        yield screen, language, theme
    for screen in ("empty", "secure", "waiting", "switching", "error", "config-error", "missing", "conflict",
                   "duplicates", "skipped", "paused-missing", "first-empty", "first-refresh", "about-update-available",
                   "about-update-failure", "about", "settings-config-error", "settings-busy", "long-name", "many-last"):
        yield screen, "zh-Hans", "light"
    for language, theme in (("zh-Hant", "dark"), ("ja", "light"), ("ko", "dark"), ("en", "light"), ("zh-Hans", "light")):
        yield "first-many", language, theme, "short"
        for screen in ("long-error", "settings"):
            yield screen, language, theme, "short"
            yield screen, language, theme, "short", "--expanded"
        for query in ("--query=ABC", "--query=no-match"):
            yield "many", language, theme, query
            yield "first-many", language, theme, "short", query
    for screen in ("active", "first", "first-confirm", "many", "settings", "about-update-available"):
        yield screen, "zh-Hans", "reduced"
        yield screen, "en", "dark", "legacy"
        yield screen, "zh-Hans", "light", "popover"


sizes = {}
for case in scenarios():
    name = "-".join(part.removeprefix("--").replace("=", "-") for part in case)
    target = args.output / (name + ".png")
    command = [contents / "MacOS/keypin", "preview", *case, "--smoke-test", f"--snapshot={target.resolve()}"]
    result = subprocess.run(command, capture_output=True, text=True, timeout=25)
    assert result.returncode == 0 and "PASS: preview window rendered" in result.stdout, f"Render failed for {name}"
    assert target.read_bytes().startswith(b"\x89PNG\r\n\x1a\n"), f"Missing snapshot for {name}"
    width, height = map(float, re.search(r"\(([\d.]+), ([\d.]+)\)", result.stdout).groups())
    assert width == (352 if "popover" in case else 388), name
    assert 100 <= height <= (420 if "short" in case else 580) + 0.5, name
    sizes[name] = [width, height]
    if case[-1].startswith("--query="):
        baseline = name.split("-query-")[0]
        if case[0] == "many":
            baseline = baseline.replace("many-", "many-200-", 1)
        assert sizes[name] == sizes[baseline], f"Filtering resized {name}"
    if len(sizes) % 10 == 0:
        print(f"Rendered {len(sizes)} panels", flush=True)
(args.output / "sizes.json").write_text(json.dumps(sizes, indent=2) + "\n")
print(f"PASS: {len(sizes)} native panels in {args.output}")
