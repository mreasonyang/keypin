#!/usr/bin/env python3
"""Exercise the packaged preview's own controls on macOS, with in-memory services."""
from itertools import product
from pathlib import Path
import argparse
import json
import plistlib
import subprocess

parser = argparse.ArgumentParser()
parser.add_argument("--preview", type=Path, default=Path("build/KeyPin Preview.app"))
parser.add_argument("--output", type=Path, default=Path("build/panel-review/flows.json"))
args = parser.parse_args()
contents = args.preview / "Contents"
with (contents / "Info.plist").open("rb") as info:
    assert plistlib.load(info)["CFBundleIdentifier"] == "app.keypin.preview", "Build the isolated preview first"

flows = ("active", "keys", "language", "lifecycle", "first-lifecycle", "first", "first-keys", "first-refresh",
         "first-source-gone", "first-save-retry", "many", "many-200", "settings",
         "settings-logs", "about-update-ready", "retry-success", "long-error", "delayed-switch", "secure")
languages = ("zh-Hans", "zh-Hant", "en", "ja", "ko")
report = {}
for language, theme, popover, flow in product(languages, ("light", "dark"), (False, True), flows):
    args_for_panel = [flow, language, theme]
    if popover:
        args_for_panel.append("popover")
    if flow in ("long-error", "first-save-retry", "many", "many-200"):
        args_for_panel.append("short")
    if flow == "settings-logs":
        args_for_panel += ["short", "--expanded"]
    name = "-".join(args_for_panel)
    result = subprocess.run([contents / "MacOS/keypin", "preview", *args_for_panel, "--walkthrough"],
                            text=True, capture_output=True, timeout=25)
    assert result.returncode == 0 and f"PASS: preview controls {flow}" in result.stdout, \
        f"{name}: {result.stdout}\n{result.stderr}"
    report[name] = [line for line in result.stdout.splitlines()
                    if line.startswith(("Pressed ", "Search ", "Editor ", "Shortcut ", "Reopened ", "Language "))]
    assert report[name], f"{name}: no control interactions"
    if len(report) % 16 == 0:
        print(f"Exercised {len(report)} UI flows", flush=True)
args.output.parent.mkdir(parents=True, exist_ok=True)
args.output.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
print(f"PASS: {len(report)} UI flows, {sum(map(len, report.values()))} actions")
