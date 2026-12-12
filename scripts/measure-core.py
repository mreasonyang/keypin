#!/usr/bin/env python3
"""Compile one isolated Swift harness per source tree on macOS, then alternate measured runs."""
import argparse
import json
import os
from pathlib import Path
import platform
import plistlib
import shutil
from statistics import median
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SCRIPTS = ROOT / "scripts"


def compile_harness(directory, source, sdk, framework):
    app = directory / "KeyPinBench.app"
    contents = app / "Contents"
    binary = contents / "MacOS/KeyPinBench"
    binary.parent.mkdir(parents=True)
    resources = contents / "Resources"
    resources.mkdir()
    for language in (source / "packaging").glob("*.lproj"):
        shutil.copytree(language, resources / language.name)
    info = dict(CFBundleExecutable=binary.name, CFBundleIdentifier="app.keypin.bench",
                CFBundlePackageType="APPL", CFBundleVersion="1", LSUIElement=True)
    (contents / "Info.plist").write_bytes(plistlib.dumps(info))

    swift = [s for s in sorted((source / "Sources/keypin").glob("*.swift")) if s.name != "Entry.swift"]
    if not swift or not (resources / "en.lproj/Localizable.strings").exists():
        raise ValueError("Expected a KeyPin source tree with bundled languages")
    swift += sorted((SCRIPTS / "benchmarks").glob("*.swift"))
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-O", "-whole-module-optimization",
                    "-sdk", sdk, "-target", platform.machine() + "-apple-macos13.0",
                    "-F", framework.parent, "-Xlinker", "-rpath", "-Xlinker", framework.parent,
                    *swift, "-o", binary], check=True)
    subprocess.run(["codesign", "--force", "--sign", "-", app], check=True)
    return binary


def summarize(rounds):
    """Pool like-for-like samples only. Preserve the raw rounds for variability checks."""
    def metric(records, getter):
        cpu, wall = [], []
        for record in records:
            processor, elapsed = getter(record)
            cpu.extend(processor)
            wall.extend(elapsed)
        return {"samples": len(cpu), "cpu": median(cpu), "wall": median(wall)}

    panel = [r["panel"] for r in rounds]
    storage = [r["storage"] for r in rounds]
    diagnostics = [r["diagnostics"] for r in rounds]
    panels = {key: metric(panel, lambda r: (r["threadSamples"][key], r["samples"][key]))
              for key in panel[0]["samples"]}
    files = {key: metric(storage, lambda r: (r[key]["cpu"]["samples"], r[key]["elapsed"]["samples"]))
             for key in storage[0] if key != "unit"}
    logs = {key: metric(diagnostics, lambda r: (r[key]["cpuSamples"], r[key]["samples"]))
            for key in diagnostics[0] if key != "unit"}
    logs["firstPrepare"] = metric(diagnostics, lambda r: ([r["prepare"]["coldCPU"]], [r["prepare"]["cold"]]))
    return {"panel": panels, "storage": files, "diagnostics": logs}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--candidate", type=Path, default=ROOT)
    parser.add_argument("--baseline", type=Path, help="Unpacked reference tree with Sources and packaging")
    parser.add_argument("--rounds", type=int, default=3)
    parser.add_argument("--output", type=Path, default=ROOT / "build/performance/core.json")
    args = parser.parse_args()
    if args.rounds < 1:
        parser.error("--rounds must be positive")
    sources = [("candidate", args.candidate.resolve())]
    if args.baseline:
        sources.insert(0, ("baseline", args.baseline.resolve()))
    sdk = subprocess.check_output(["xcrun", "--show-sdk-path"], text=True).strip()
    framework = Path(subprocess.check_output(["python3", SCRIPTS / "sparkle-path.py",
                                              "framework", ROOT / ".build/release"], text=True).strip())
    report = {"architecture": platform.machine(), "macOS": platform.mac_ver()[0],
              "rounds": args.rounds, "order": [], "runs": {label: [] for label, _ in sources}}
    checksum = None
    # Finish all compilation before timing. Use local unsigned fixture data
    # and a temporary home for each run, even for system-language fallback.
    with tempfile.TemporaryDirectory(prefix="keypin-core-") as path:
        tmp = Path(path)
        executables = {label: compile_harness(tmp / label, tree, sdk, framework) for label, tree in sources}
        for index in range(args.rounds):
            for label, _ in (sources if index % 2 == 0 else reversed(sources)):
                home = tmp / f"home-{label}-{index}"
                home.mkdir()
                env = {**os.environ, "HOME": str(home), "CFFIXED_USER_HOME": str(home)}
                results = {}
                for suite in ("panel", "storage", "diagnostics"):
                    data = subprocess.check_output([executables[label], suite], env=env, timeout=240)
                    results[suite] = json.loads(data)
                value = results["panel"]["checksum"]
                if checksum is not None and value != checksum:
                    raise ValueError("Different panel workload results, inspect before comparing timings")
                checksum = value
                report["runs"][label].append(results)
                report["order"].append(label)
                print(f"Completed {label} round {index + 1}", flush=True)
    report["median"] = {label: summarize(rounds) for label, rounds in report["runs"].items()}
    report["units"] = {"panel": "microseconds/op, main thread CPU",
                       "storage": "microseconds/op, process CPU",
                       "diagnostics": "milliseconds/batch, process CPU"}
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(report, indent=2) + "\n")


if __name__ == "__main__":
    main()
