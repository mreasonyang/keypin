#!/usr/bin/env python3
"""Render the isolated KeyPin preview on macOS for local visual review."""
from itertools import product
from functools import lru_cache
from pathlib import Path
import argparse
import json
import plistlib
import re
import subprocess

parser = argparse.ArgumentParser()
parser.add_argument("--preview", type=Path, default=Path("build/KeyPin Preview.app"))
parser.add_argument("--output", type=Path, default=Path("build/panel-review"))
parser.add_argument("--accessibility", action="store_true", help="Check native accessibility roles, names, and state")
parser.add_argument("--quick", action="store_true", help="Run a representative subset during development")
args = parser.parse_args()
contents = args.preview / "Contents"
with (contents / "Info.plist").open("rb") as info:
    assert plistlib.load(info)["CFBundleIdentifier"] == "app.keypin.preview", "Build the isolated preview first"
args.output.mkdir(parents=True, exist_ok=True)


def scenarios():
    if args.quick:
        yield "active", "zh-Hans", "light", "popover"
        yield "paused", "zh-Hans", "light", "popover"
        yield "secure", "zh-Hans", "light", "popover"
        yield "artwork", "zh-Hans", "light"
        yield "first-artwork", "ja", "dark", "popover"
        yield "first", "ko", "dark"
        yield "first-confirm", "zh-Hant", "light", "popover"
        yield "settings", "en", "light", "popover", "short", "--expanded"
        yield "settings-logs", "zh-Hans", "light", "popover", "--exercise"
        yield "settings-logs", "en", "dark", "popover", "short", "--expanded", "--exercise"
        yield "about-update-available", "en", "dark"
        yield "long-error", "ja", "light", "short", "--expanded"
        yield "many-200", "en", "light"
        for query in ("ABC", "demo.abc", "demo.1", "no-match"):
            yield "many", "en", "light", f"--query={query}"
        yield "many-last", "ko", "dark", "popover"
        return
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
        yield "many", language, theme, "--query=demo.abc"
        yield "many", language, theme, "--query=squirrel"
        yield "many", language, theme, "--query=demo.1"
    for screen in ("active", "first", "first-confirm", "many", "settings", "about-update-available"):
        yield screen, "zh-Hans", "reduced"
        yield screen, "en", "dark", "legacy"
        yield screen, "zh-Hans", "light", "popover"
    # The status copy has 36 fewer points in the actual menu-bar presentation.
    # Include each locale and the long-name fallback at that width.
    for language in ("zh-Hans", "zh-Hant", "en", "ja", "ko"):
        for screen in ("active", "paused", "paused-missing", "secure", "waiting", "switching", "skipped",
                       "paused-long-name", "first-confirm", "first-long-confirm", "about-update-ready"):
            if language == "zh-Hans" and screen in ("active", "first-confirm"):
                continue
            yield screen, language, "light", "popover"
    for screen in ("first-refresh", "first-source-gone", "first-save-retry", "first-login-error",
                   "settings-login-error", "retry-success", "delayed-switch"):
        yield screen, "zh-Hans", "light", "short", "--exercise"
        if screen in ("first-source-gone", "first-save-retry"):
            yield screen, "zh-Hans", "light", "short", "--exercise", "--recover"
    # Test the least forgiving combinations of width, copy, and appearance.
    for language in ("zh-Hans", "zh-Hant", "en", "ja", "ko"):
        for screen in ("active", "paused", "secure", "first", "first-confirm", "settings",
                       "about-update-available", "duplicates", "empty", "many-last"):
            yield screen, language, "dark", "popover"
        yield "settings", language, "dark", "popover", "short", "--expanded"
        yield "first-many", language, "light", "popover", "short"
        yield "active", language, "light", "popover", "--query=no-match"
        yield "active", language, "light", "popover", "--query=ABC"
        yield "active", language, "light", "popover", "--query=demo.abc"
        yield "settings-logs", language, "light", "popover", "--exercise"
        yield "settings-logs", language, "light", "short", "--expanded", "--exercise"
        yield "settings-logs", language, "dark", "popover", "short", "--expanded", "--exercise"
        yield "artwork", language, "dark", "popover"
        yield "first-artwork", language, "light", "popover"
    for theme in ("light", "dark"):
        yield "artwork", "zh-Hans", theme
        yield "first-artwork", "zh-Hans", theme
    for theme, screen in product(("light", "dark"), ("active", "first", "first-confirm", "settings",
                                                      "about-update-ready", "config-error", "many")):
        yield screen, "zh-Hans", theme, "contrast"
    for language, query in product(("zh-Hans", "zh-Hant", "en", "ja", "ko"), ("no-match", "demo")):
        yield "single", language, "light", "popover", f"--query={query}"


@lru_cache
def strings(language):
    path = contents / "Resources" / f"{language}.lproj/Localizable.strings"
    return json.loads(subprocess.check_output(["/usr/bin/plutil", "-convert", "json", "-o", "-", path]))


def audit(case, name, output, width, height):
    screen, language = case[:2]
    localized = strings(language)
    nodes = json.loads(next(line[3:] for line in output.splitlines() if line.startswith("AX ")))
    controls = {node["id"]: node for node in nodes if node["id"]}

    def check(identifier, role, key=None, enabled=True, value=None):
        node = controls.get(identifier)
        assert node and node["role"] == role, f"{name}: missing {identifier} ({role})"
        assert node["enabled"] == enabled, f"{name}: unexpected enabled state on {identifier}"
        if key:
            assert node["label"] == localized[key], f"{name}: incorrect localized name on {identifier}"
        if value is not None:
            assert node["value"] == value, f"{name}: incorrect value on {identifier}"
        return node

    def visible(identifier):
        bounds = controls.get(identifier, {}).get("bounds")
        assert bounds, f"{name}: missing geometry for {identifier}"
        x, y, w, h = bounds
        assert x >= -1 and y >= -1 and x + w <= width + 1 and y + h <= height + 1, \
            f"{name}: {identifier} outside {width} x {height}: {bounds}"
        return bounds

    # Rows and long diagnostics can scroll. Navigation, status, and primary
    # actions must stay completely inside the host, even on short displays.
    fixed = ("settings", "toggle-search", "pin-status", "keeping-enabled", "keyboard-settings", "quit",
             "setup-back", "setup-skip", "setup-progress", "setup-next", "back", "review-available-update")
    for identifier in fixed:
        if identifier in controls:
            visible(identifier)
    for left, right in (("keyboard-settings", "quit"), ("pin-status", "keeping-enabled"),
                        ("setup-progress", "setup-next"), ("toggle-search", "settings"),
                        ("setup-back", "setup-skip")):
        if left in controls and right in controls:
            x, _, w, _ = visible(left)
            assert x + w <= visible(right)[0], f"{name}: {left} overlaps {right}"
    for node in nodes:
        if node["role"] in ("AXButton", "AXCheckBox", "AXTextField", "AXLink", "AXMenuButton"):
            assert node["label"], f"{name}: unnamed {node['role']} ({node['id']})"
    filtered = any(option.startswith("--query=") for option in case)
    if screen in ("active", "paused", "paused-missing", "secure", "config-error", "paused-long-name", "artwork"):
        assert sum(node["role"] == "AXCheckBox" and node["label"] == localized["ui.keep"]
                   for node in nodes) == 1, f"{name}: expected a single keeping switch"
        status = check("pin-status", "AXStaticText")
        assert status["value"], f"{name}: missing status explanation"
        if screen == "secure":
            assert status["value"] == localized["ui.secure-resume"], name
        if screen in ("active", "artwork"):
            assert status["value"] == localized["ui.active-source"].replace("%@", "鼠须管 · 简体中文"), name
        keeping = screen in ("active", "secure", "artwork")
        check("keeping-enabled", "AXCheckBox", "ui.keep", screen not in ("paused-missing", "config-error"),
              "1" if keeping else "0")
        check("settings", "AXButton", "ui.preferences")
        check("toggle-search", "AXButton", "ui.close-search" if filtered else "ui.search")
        if filtered:
            check("source-search", "AXTextField", "ui.search")
            visible("clear-no-results" if "--query=no-match" in case else "source-demo.abc")
        if screen in ("active", "secure", "artwork") and not filtered:
            target = check("source-demo.squirrel", "AXButton")
            assert localized["ui.target"] in target["value"], name
            assert (localized["ui.current-badge"] in target["value"]) == (screen in ("active", "artwork")), name
            visible("source-demo.squirrel")
    if screen in ("many", "first-many", "many-200", "many-last", "long-error"):
        check("setup-search" if screen == "first-many" else "source-search", "AXTextField", "ui.search")
    if screen in ("many-200", "many-last"):
        selected = "source-demo.198" if screen == "many-last" else "source-demo.squirrel"
        x, y, w, h = visible(selected)
        viewports = [node["bounds"] for node in nodes if node["role"] == "AXScrollArea" and node.get("bounds")]
        assert any(left - 1 <= x and top - 1 <= y and left + width + 1 >= x + w and top + height + 1 >= y + h
                   for left, top, width, height in viewports), f"{name}: {selected} clipped by list viewport"
    if screen == "empty":
        visible("source-refresh")
    if screen == "single":
        visible("clear-no-results" if "--query=no-match" in case else "source-demo.squirrel")
    if "--query=demo.abc" in case:
        assert "demo.abc" in check("source-demo.abc", "AXButton")["label"], name
    if "--query=squirrel" in case:
        pinned = check("source-demo.squirrel", "AXButton")
        assert "demo.squirrel" in pinned["label"], name
        assert all(localized[k] in pinned["value"] for k in ("ui.target", "ui.current-badge")), name
        assert "source-demo.abc" not in controls, name
        visible("source-demo.squirrel")
        visible("clear-source-filter")
    if "--query=demo.1" in case:
        for suffix in ("1", "10", "11", "12"):
            row_id = "source-demo." + suffix
            assert "demo." + suffix in check(row_id, "AXButton")["label"], name
            visible(row_id)
    if "--query=ABC" in case or "--query=demo.abc" in case:
        visible("filter-count")
        clear = visible("clear-source-filter")
        row = visible("source-demo.abc")
        assert row[1] + row[3] <= clear[1], f"{name}: search controls obscure the result"
    if screen in ("first", "first-empty", "first-confirm", "first-long-confirm", "first-many", "first-source-gone", "first-artwork"):
        check("setup-skip", "AXButton", "setup.skip")
        can_proceed = screen != "first-empty" and "--query=no-match" not in case
        if screen == "first-source-gone" and "--recover" not in case:
            can_proceed = False
        check("setup-next", "AXButton", enabled=can_proceed)
        if screen.endswith("confirm") or screen == "first-artwork":
            check("setup-back", "AXButton", "ui.back")
            check("setup-keep", "AXCheckBox", "setup.keep", value="1")
            check("setup-login", "AXCheckBox", "panel.login", value="0")
    if screen == "settings":
        check("login-enabled", "AXCheckBox", "panel.login", value="1")
        check("language", "AXMenuButton", "panel.language")
        check("diagnostic-metadata", "AXCheckBox", "panel.diagnostic-metadata", value="0")
        assert ("shortcut-list" in controls) == ("--expanded" in case), name
    if screen == "settings-logs":
        check("diagnostic-logs", "AXButton", "ui.diagnostic-logs")
        check("diagnostic-folder-error", "AXStaticText", value=localized["warn.diagnostic-logs"])
        action = visible("diagnostic-logs")
        error = visible("diagnostic-folder-error")
        assert action[1] + action[3] <= error[1] + 1, f"{name}: log retry overlaps its error"
    if screen in ("about-update-ready", "about-update-available"):
        check("check-updates", "AXButton", "about.review" if screen.endswith("available") else "about.check")
        check("automatic-update-checks", "AXCheckBox", "about.automatic-checks", value="0")
        check("automatic-update-downloads", "AXCheckBox", "about.automatic-downloads", False, "0")
    if screen == "duplicates":
        assert check("source-demo.abc", "AXButton")["label"] != check("source-demo.other.abc", "AXButton")["label"], name
    return len(controls)


sizes = {}
audits = {}
audit_errors = []
for case in scenarios():
    name = "-".join(part.removeprefix("--").replace("=", "-") for part in case)
    target = args.output / (name + ".png")
    command = [contents / "MacOS/keypin", "preview", *case, "--smoke-test", f"--snapshot={target.resolve()}"]
    if args.accessibility:
        command.append("--accessibility")
    result = subprocess.run(command, capture_output=True, text=True, timeout=25)
    detail = next((line for line in result.stderr.splitlines() if line.startswith("Unexpected state in ")), "")
    assert result.returncode == 0 and "PASS: preview window rendered" in result.stdout, \
        f"Render failed for {name} (exit {result.returncode}) {detail}"
    width, height = map(float, re.search(r"\(([\d.]+), ([\d.]+)\)", result.stdout).groups())
    if args.accessibility:
        try:
            audits[name] = audit(case, name, result.stdout, width, height)
        except AssertionError as error:
            audit_errors.append(str(error))
            print(f"FAIL: {error}", flush=True)
    assert target.read_bytes().startswith(b"\x89PNG\r\n\x1a\n"), f"Missing snapshot for {name}"
    assert width == (352 if "popover" in case else 388), name
    assert 100 <= height <= (420 if "short" in case else 580) + 0.5, name
    sizes[name] = [width, height]
    if "popover" in case and case[0] in ("paused", "paused-missing", "secure", "waiting", "switching",
                                         "skipped", "paused-long-name"):
        assert sizes[name] == sizes[f"active-{case[1]}-{case[2]}-popover"], f"Status moved the list in {name}"
    if case[-1].startswith("--query="):
        baseline = name.split("-query-")[0]
        if case[0] == "many":
            baseline = baseline.replace("many-", "many-200-", 1)
        elif case[0] in ("active", "single"):
            # The first click reveals a search bar. Typing after that must
            # never change the height of this short picker.
            baseline += "-query-no-match"
        assert sizes[name] == sizes[baseline], f"Filtering resized {name}"
    if len(sizes) % 10 == 0:
        print(f"Rendered {len(sizes)} panels", flush=True)
(args.output / "sizes.json").write_text(json.dumps(sizes, indent=2) + "\n")
if args.accessibility:
    (args.output / "accessibility.json").write_text(json.dumps(audits, indent=2) + "\n")
    if audit_errors:
        raise SystemExit(f"{len(audit_errors)} panels failed accessibility checks")
    print(f"PASS: accessibility checks on {len(audits)} panels")
print(f"PASS: {len(sizes)} native panels in {args.output}")
