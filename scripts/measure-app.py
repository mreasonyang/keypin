#!/usr/bin/env python3
"""Compare local KeyPin development packages in disposable homes on macOS."""
import argparse
import ctypes as c
import importlib.util
import json
from pathlib import Path
import platform
import plistlib
import resource
from statistics import median
import subprocess
import tempfile
import time
import uuid


# Reuse the same profile isolation and configuration checks as the packaged E2E.
spec = importlib.util.spec_from_file_location("app_e2e", Path(__file__).with_name("test-app-e2e.py"))
e2e = importlib.util.module_from_spec(spec)
spec.loader.exec_module(e2e)


class UsageV2(c.Structure):
    """Darwin rusage_info_v2 from sys/resource.h."""
    _fields_ = [("uuid", c.c_uint8 * 16)] + [(k, c.c_uint64) for k in (
        "user", "system", "idle_wakeups", "interrupt_wakeups", "pageins", "wired",
        "resident", "footprint", "start", "exit", "child_user", "child_system",
        "child_idle", "child_interrupt", "child_pageins", "child_elapsed", "read", "written")]


lib = c.CDLL(None, use_errno=True)
lib.proc_pid_rusage.argtypes = (c.c_int, c.c_int, c.POINTER(UsageV2))
timebase = (c.c_uint32 * 2)()
e2e.require(lib.mach_timebase_info(c.byref(timebase)) == 0, "Missing Mach timebase")
ms_per_tick = timebase[0] / timebase[1] / 1e6


def sample(pid):
    value = UsageV2()
    if lib.proc_pid_rusage(pid, 2, c.byref(value)) != 0:
        raise OSError(c.get_errno(), "Could not sample the test process")
    return value


def child_cpu_ms():
    usage = resource.getrusage(resource.RUSAGE_CHILDREN)
    return (usage.ru_utime + usage.ru_stime) * 1000


def measure(profile, package, seconds, repeats):
    build = profile.replace(package / "KeyPin.app")
    preview = package / "KeyPin Preview.app/Contents"
    info = plistlib.loads((preview / "Info.plist").read_bytes())
    e2e.require(info["CFBundleIdentifier"] == "app.keypin.preview", "Expected isolated preview")
    unavailable = "benchmark.unavailable." + uuid.uuid4().hex
    current = profile.cli()["current"]["id"]
    e2e.require(current and not any(s["id"] == unavailable for s in profile.cli("list")), "Invalid benchmark fixture")
    profile.write(current, False)
    result = {}
    # CLI and render CPU include process startup. The preview's one-second
    # capture delay is deliberately absent from CPU time, not subtracted from wall time.
    for name, operation in (
        ("status", profile.cli),
        # The generated ID doesn't match the saved, paused target. The helper
        # must return stale (76) before inspecting or changing the keyboard.
        ("helperStale", lambda: e2e.run(profile.helper, "focus", unavailable, "--automatic",
                                       env=profile.env, expected=76)),
        ("picker", lambda: render(preview, "active", profile.env)),
        ("list200", lambda: render(preview, "many-200", profile.env)),
    ):
        operation()
        for _ in range(repeats):
            cpu, start = child_cpu_ms(), time.monotonic()
            operation()
            elapsed = (time.monotonic() - start) * 1000
            result.setdefault(name + "CPUms", []).append(child_cpu_ms() - cpu)
            if name in ("status", "helperStale"):
                result.setdefault(name + "WallMs", []).append(elapsed)

    # Neither profile can switch the user's keyboard. The second target is a
    # freshly generated, nonexistent source, even if secure input ends mid-run.
    for state in ("paused", "missing_source"):
        profile.write(current if state == "paused" else unavailable, state != "paused")
        with profile.background() as pid:
            started = time.monotonic()
            while not profile.snapshot(pid, state):
                e2e.require(time.monotonic() - started < 12, "First runtime state timed out")
                time.sleep(0.004)
            # A readiness proxy from Popen returning until the first matching
            # diagnostic appears. This is neither load time nor frame latency.
            result[state + "FirstEventMs"] = [(time.monotonic() - started) * 1_000]
            profile.verify_start(pid, state)
            time.sleep(2.6)  # include the first fallback check in warmup
            a = sample(pid)
            start = time.monotonic()
            time.sleep(seconds)
            b = sample(pid)
            elapsed = time.monotonic() - start
            cpu = (b.user + b.system - a.user - a.system) * ms_per_tick
            result[state + "CPUmsPerMin"] = [cpu * 60 / elapsed]
            result[state + "FootprintMiB"] = [(a.footprint + b.footprint) / (2 * 1024 * 1024)]
            result[state + "RSSMiB"] = [(a.resident + b.resident) / (2 * 1024 * 1024)]
            result[state + "SampleSeconds"] = [elapsed]
            result[state + "IdleWakeups"] = [b.idle_wakeups - a.idle_wakeups]
            result[state + "InterruptWakeups"] = [b.interrupt_wakeups - a.interrupt_wakeups]
            result[state + "BytesWritten"] = [b.written - a.written]
    sizes = {"main": profile.binary.stat().st_size, "helper": profile.helper.stat().st_size,
             "bundle": sum(f.stat().st_size for f in profile.app.rglob("*") if not f.is_symlink() and f.is_file())}
    return build, result, sizes


def render(contents, scene, env):
    output = e2e.run(contents / "MacOS/keypin", "preview", scene, "zh-Hans", "light", "--smoke-test", env=env)
    e2e.require(b"PASS: preview window rendered" in output, "Isolated panel failed to render")


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--candidate", type=Path, default=Path("build"))
    p.add_argument("--baseline", type=Path)
    p.add_argument("--seconds", type=float, default=70, help="Idle window, including one 60s catalog refresh by default")
    p.add_argument("--repeats", type=int, default=5)
    p.add_argument("--rounds", type=int, default=3)
    p.add_argument("--output", type=Path, default=Path("build/performance/app.json"))
    args = p.parse_args()
    e2e.require(args.seconds >= 4 and args.rounds >= 1 and args.repeats >= 1, "Use positive sample counts and >=4s idle")
    packages = [("candidate", args.candidate)]
    if args.baseline:
        packages.insert(0, ("baseline", args.baseline))
    report = {"architecture": platform.machine(), "macOS": platform.mac_ver()[0],
              "seconds": args.seconds, "repeats": args.repeats, "rounds": args.rounds}
    for index in range(args.rounds):
        for key, package in (packages if index % 2 == 0 else reversed(packages)):
            with tempfile.TemporaryDirectory(prefix="keypin-bench-") as directory:
                build, samples, sizes = measure(e2e.Profile(Path(directory)), package.resolve(), args.seconds, args.repeats)
            entry = report.setdefault(key, {"build": build, "bytes": sizes, "samples": {}})
            e2e.require(entry["bytes"] == sizes and entry["build"] == build, "Build changed between rounds")
            for metric, observations in samples.items():
                entry["samples"].setdefault(metric, []).extend(round(v, 5) for v in observations)
            entry["median"] = {metric: round(median(v), 5) for metric, v in entry["samples"].items()}
            print(f"Round {index + 1} {key}", json.dumps(entry["median"]), flush=True)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(report, indent=2) + "\n")


if __name__ == "__main__":
    main()
