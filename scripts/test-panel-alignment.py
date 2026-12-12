#!/usr/bin/env python3
"""Compare control placement across languages, appearances and native panel states."""
from concurrent.futures import ThreadPoolExecutor
from itertools import combinations, product
from pathlib import Path
import argparse
import hashlib
import json
import plistlib
import re
import subprocess


languages = ("zh-Hans", "zh-Hant", "en", "ja", "ko")
routine = ("active", "paused", "secure", "waiting", "switching")
states = (*routine, "error", "config-error", "missing", "conflict")
header = ("settings", "toggle-search", "keeping-enabled", "pin-status")
sources = ("source-demo.abc", "source-demo.squirrel")
footer = ("keyboard-settings", "quit")
controls = (*header, *sources, *footer)


def capture(binary, snapshots, case):
    state, language, theme, shell = case
    arguments = [state, language, theme]
    if shell == "popover":
        arguments.append(shell)
    target = snapshots / ("-".join(arguments) + ".png")
    result = subprocess.run([binary, "preview", *arguments, "--smoke-test", "--accessibility",
                             f"--snapshot={target.resolve()}"], timeout=35, capture_output=True, text=True)
    assert result.returncode == 0 and "PASS: preview window rendered" in result.stdout, case
    width, height = map(float, re.search(r"\(([\d.]+), ([\d.]+)\)", result.stdout).groups())
    nodes = json.loads(next(line[3:] for line in result.stdout.splitlines() if line.startswith("AX ")))
    bounds = {}
    for key in controls:
        matches = [node.get("bounds") for node in nodes if node["id"] == key]
        assert len(matches) == 1 and matches[0], (case, key, "Expected one control with a frame")
        bounds[key] = matches[0]
        x, y, w, h = bounds[key]
        assert x >= 0 and y >= 0 and w > 0 and h > 0 and x + w <= width + 1 and y + h <= height + 1, (case, key)
    for first, second in combinations(controls, 2):
        x, y, w, h = bounds[first]
        u, v, other_w, other_h = bounds[second]
        assert x + w <= u or u + other_w <= x or y + h <= v or v + other_h <= y, (case, first, second)
    assert width == (352 if shell == "popover" else 388), case
    assert all(bounds[key][3] == 40 for key in sources), case
    assert bounds[sources[1]][1] - bounds[sources[0]][1] == 42, case
    return case, {"size": [width, height], "bounds": bounds, "pngSHA256": hashlib.sha256(target.read_bytes()).hexdigest()}


def delta(a, b):
    return max(abs(x - y) for x, y in zip(a, b))


def bottom_frame(item, key):
    x, y, w, h = item["bounds"][key]
    return x, item["size"][1] - y, w, h


def compare(rows):
    top = frame = bottom = 0
    for (state, language, _, shell), item in rows.items():
        base = rows["active", "zh-Hans", "light", shell]
        # Titles vary by language. Localized footer buttons must stay fixed
        # relative to the bottom when a warning changes the panel height.
        localized = rows["active", language, "light", shell]
        for key in header:
            top = max(top, delta(item["bounds"][key], base["bounds"][key]))
        for key in footer:
            bottom = max(bottom, delta(bottom_frame(item, key), bottom_frame(localized, key)))
        # With no warning, even the list origin should be unchanged.
        if state in routine:
            frame = max(frame, delta(item["size"], base["size"]))
            for key in sources:
                frame = max(frame, delta(item["bounds"][key], base["bounds"][key]))
    return dict(cases=len(rows), observations=len(rows) * len(controls),
                routineCases=sum(case[0] in routine for case in rows),
                headerMaxDeltaPt=top, normalFrameMaxDeltaPt=frame, footerAnchorMaxDeltaPt=bottom)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--preview", type=Path, default=Path("build/KeyPin Preview.app"))
    parser.add_argument("--output", type=Path, default=Path("build/panel-alignment/geometry.json"))
    args = parser.parse_args()
    contents = args.preview / "Contents"
    with (contents / "Info.plist").open("rb") as info:
        assert plistlib.load(info)["CFBundleIdentifier"] == "app.keypin.preview", "Build the isolated preview first"
    snapshots = args.output.parent / "geometry-screens"
    snapshots.mkdir(parents=True, exist_ok=True)
    cases = product(states, languages, ("light", "dark"), ("window", "popover"))
    rows = {}
    with ThreadPoolExecutor(max_workers=2) as pool:
        for case, row in pool.map(lambda item: capture(contents / "MacOS/keypin", snapshots, item), cases):
            rows[case] = row
            if len(rows) % 20 == 0:
                print("Geometry checks", len(rows), flush=True)
    summary = compare(rows)
    report = {"summary": summary, "controls": {"-".join(k): v for k, v in rows.items()}}
    args.output.write_text(json.dumps(report, separators=(",", ":")) + "\n")
    print(summary, flush=True)
    assert max(summary[k] for k in ("headerMaxDeltaPt", "normalFrameMaxDeltaPt", "footerAnchorMaxDeltaPt")) <= 1
    print("PASS: native anchors, button separation, list row geometry and routine state transitions")


if __name__ == "__main__":
    main()
