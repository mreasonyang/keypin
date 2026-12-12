#!/usr/bin/env python3
"""Measure a passive native KeyPin panel, verify visible selection, and optionally capture its own content."""
import argparse
import importlib.util
import json
import os
from pathlib import Path
import platform
import resource
from statistics import median
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SCRIPTS = ROOT / "scripts"
spec = importlib.util.spec_from_file_location("core", SCRIPTS / "measure-core.py")
core = importlib.util.module_from_spec(spec)
spec.loader.exec_module(core)


def child_cpu_ms():
    usage = resource.getrusage(resource.RUSAGE_CHILDREN)
    return (usage.ru_utime + usage.ru_stime) * 1000


def environment(home):
    home.mkdir()
    env = {**os.environ, "HOME": str(home), "CFFIXED_USER_HOME": str(home)}
    env.pop("KEYPIN_BENCH_VIEW", None)
    return env


def exercise(binary, env, label):
    output = subprocess.check_output([binary, "interaction"], env=env, timeout=150)
    row = json.loads(output)
    if row["appliedChanges"] != 1 or row["confirmedRow"] != 73 or row["sourceCount"] != 200:
        raise ValueError(f"{label}: wrong selection after 72 moves")
    checkpoints = row["fullyVisible"]
    if len(checkpoints) != 14:
        raise ValueError(f"{label}: incomplete visibility checks")
    missing = [name for name, visible in checkpoints.items() if not visible]
    if label == "candidate" and missing:
        raise ValueError(f"Expected the entire active row to be visible at {missing}")
    for metric in ("mainCPUms", "processCPUms"):
        for action in ("edit", "down"):
            values = row[metric][action]
            if len(values) != 5 or min(values) <= 0:
                raise ValueError(f"{label}: invalid {metric} samples for {action}")
    return row


def window(binary, count, env):
    start = child_cpu_ms()
    output = subprocess.check_output([binary, "window" + count], env=env, timeout=40)
    cpu = child_cpu_ms() - start
    row = json.loads(output)
    row["cpuMs"]["childTotal"] = cpu
    if row["sourceCount"] != int(count) or row["cpuMs"]["throughSnapshot"] <= 0 or min(row["cpuMs"].values()) < 0:
        raise ValueError(f"Invalid {count}-item presentation")
    return row


def summarize(report):
    def same_dimensions(groups):
        sizes = {(r["windowWidth"], r["windowHeight"]) for group in groups for r in group}
        if len(sizes) != 1:
            raise ValueError(f"Different panel sizes, inspect before comparing CPU samples: {sizes}")

    same_dimensions(report["runs"].values())
    for count in ("2", "200"):
        same_dimensions(group[count] for group in report["windowRuns"].values())
    for label, runs in report["runs"].items():
        report["median"][label] = {
            clock: {op: median(x for run in runs for x in run[clock][op]) for op in ("edit", "down")}
            for clock in ("mainCPUms", "processCPUms")
        }
        report["windowMedian"][label] = {
            count: {metric: median(row["cpuMs"][metric] for row in rows) for metric in rows[0]["cpuMs"]}
            for count, rows in report["windowRuns"][label].items()
        }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", type=Path, help="Unpacked reference tree with Sources and packaging")
    parser.add_argument("--candidate", type=Path, default=ROOT)
    parser.add_argument("--rounds", type=int, default=4)
    parser.add_argument("--repeats", type=int, default=3, help="New processes per list size in each round")
    parser.add_argument("--output", type=Path, default=ROOT / "build/performance/interaction.json")
    parser.add_argument("--snapshots", type=Path, help="Also save PNGs under this directory in a separate run")
    args = parser.parse_args()
    if args.rounds < 1 or args.repeats < 1:
        parser.error("Use positive round and repeat counts")
    sources = [("candidate", args.candidate.resolve())]
    if args.baseline:
        sources.insert(0, ("baseline", args.baseline.resolve()))
    report = {
        "architecture": platform.machine(), "macOS": platform.mac_ver()[0],
        "scope": "Optimized passive 200-source window. Includes field edits, local key equivalents, SwiftUI updates "
                 "and displayIfNeeded. Visibility probes are outside timed blocks. Durations are CPU ms per action.",
        "windowScope": "New process and passive NSWindow with in-memory services. Presentation covers creation of "
                       "the host through deferred updates before cacheDisplay. CPU measurements exclude sleep time.",
        "rounds": args.rounds, "repeats": args.repeats, "order": [],
        "runs": {label: [] for label, _ in sources}, "median": {},
        "windowRuns": {label: {"2": [], "200": []} for label, _ in sources}, "windowMedian": {},
    }
    sdk = subprocess.check_output(["xcrun", "--show-sdk-path"], text=True).strip()
    framework = Path(subprocess.check_output(["python3", SCRIPTS / "sparkle-path.py", "framework",
                                              ROOT / ".build/release"], text=True).strip())
    with tempfile.TemporaryDirectory(prefix="keypin-interaction-") as directory:
        root = Path(directory)
        executables = {label: core.compile_harness(root / label, tree, sdk, framework) for label, tree in sources}
        for index in range(args.rounds):
            for label, _ in (sources if index % 2 == 0 else reversed(sources)):
                env = environment(root / f"home-{index}-{label}")
                binary = executables[label]
                row = exercise(binary, env, label)
                report["runs"][label].append(row)
                for iteration in range(args.repeats):
                    for count in (("2", "200") if (index + iteration) % 2 == 0 else ("200", "2")):
                        report["windowRuns"][label][count].append(window(binary, count, env))
                report["order"].append(label)
                timings = {key: round(median(values), 3) for key, values in row["mainCPUms"].items()}
                missed = [key for key, visible in row["fullyVisible"].items() if not visible]
                print(f"Round {index + 1} {label}", timings, "clipped:", missed, flush=True)
        summarize(report)
        if args.snapshots:
            for label, binary in executables.items():
                dest = args.snapshots.resolve() / label
                dest.mkdir(parents=True, exist_ok=True)
                env = environment(root / f"capture-{label}")
                env["KEYPIN_BENCH_VIEW"] = str(dest)
                row = exercise(binary, env, label)
                if any(not (dest / (key + ".png")).is_file() for key in row["fullyVisible"]):
                    raise ValueError(f"{label}: incomplete captures")
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(report, indent=2) + "\n")
    print("PASS: native interaction measurements", args.output)


if __name__ == "__main__":
    main()
