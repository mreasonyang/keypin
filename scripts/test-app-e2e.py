#!/usr/bin/env python3
"""Exercise the signed CLI, GUI, and focus helper together in a disposable home."""
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
from pathlib import Path
import argparse
import json
import os
import platform
import plistlib
import re
import stat
import shutil
import subprocess
import tempfile
import time
import uuid


CLI_COMMANDS = {"status", "list", "resume", "pause", "toggle", "apply"}
ERROR_CODES = {"invalid_config", "config_write_failed", "missing_source", "no_target",
               "runtime_unavailable", "operation_failed", "secure_input"}


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def run(*args, env=None, expected=0):
    result = subprocess.run(args, env=env, capture_output=True, timeout=20)
    if result.returncode != expected:
        # Report only known commands and error codes, never system metadata,
        # paths from diagnostics, identifiers or the raw response.
        label = Path(args[0]).name
        detail = ""
        if "--json" in args and args[1] in CLI_COMMANDS:
            label += f" {args[1]}"
            try:
                code = json.loads(result.stdout)["error"]["code"]
                if isinstance(code, str) and code in ERROR_CODES:
                    detail = f" ({code})"
            except (ValueError, KeyError, TypeError):
                pass
        raise RuntimeError(f"{label} returned {result.returncode}, expected {expected}{detail}")
    return result.stdout


def wait_for(check, message):
    deadline = time.monotonic() + 12
    while time.monotonic() < deadline:
        value = check()
        if value:
            return value
        time.sleep(0.08)
    raise RuntimeError(message)


class Profile:
    def __init__(self, root):
        self.root = root
        self.home = root / "home"
        self.app = root / "Applications/KeyPin.app"
        self.binary = self.app / "Contents/MacOS/keypin"
        self.helper = self.app / "Contents/Helpers/KeyPin Focus Helper.app/Contents/MacOS/keypin-focus"
        self.config = self.home / "Library/Application Support/KeyPin/config.json"
        self.agent = self.home / "Library/LaunchAgents/app.keypin.plist"
        self.link = self.home / ".local/bin/keypin"
        self.log = self.home / "Library/Logs/KeyPin/diagnostics.jsonl"
        self.overrides = {"HOME": str(self.home), "CFFIXED_USER_HOME": str(self.home)}
        self.env = {**os.environ, **self.overrides}
        for path in (self.app, self.config, self.agent, self.link):
            path.parent.mkdir(parents=True, exist_ok=True)

    def cli(self, command="status", error=None):
        require(command in CLI_COMMANDS, "Unsafe test command")
        reply = json.loads(run(self.binary, command, "--json", env=self.env, expected=1 if error else 0))
        require(reply["schemaVersion"] == 1 and reply["command"] == command, "Invalid JSON response")
        require(reply["ok"] == (error is None), f"Inconsistent status for {command}")
        if error:
            require(reply["error"]["code"] == error, f"Expected {error} for {command}")
            return
        return reply["sources" if command == "list" else "status"]

    def replace(self, source, *, previous=False):
        if self.app.exists():
            shutil.rmtree(self.app)
        run("/usr/bin/ditto", source, self.app)
        run("/usr/bin/codesign", "--verify", "--deep", "--strict", self.app)
        info = plistlib.loads((self.app / "Contents/Info.plist").read_bytes())
        require(info["CFBundleIdentifier"] == "app.keypin", "Expected the packaged KeyPin application")
        require(previous or not info.get("SUFeedURL"), "Use a development build with live updates disabled")
        # Each different executable must prove that Foundation resolves the temporary
        # home before it is allowed to write anything or launch the background GUI.
        original = self.config.with_suffix(".preserved")
        if self.config.exists():
            self.config.replace(original)
        sentinel = f"test.unavailable.{uuid.uuid4().hex}"
        self.write(sentinel, False)
        status = self.cli()
        require(status.get("target", {}).get("id") == sentinel and not status["running"],
                "Refusing to run outside the isolated profile")
        if original.exists():
            original.replace(self.config)
        else:
            self.config.unlink()
        return f'{info["CFBundleShortVersionString"]} ({info["CFBundleVersion"]})'

    def write(self, source, enabled):
        self.config.write_text(json.dumps({"sourceID": source, "enabled": enabled,
                                           "language": "ja", "onboardingCompleted": True}))

    def check_cli(self, toggle_batches=1):
        self.config.unlink(missing_ok=True)
        require("target" not in self.cli(), "Unexpected target on first launch")
        self.cli("resume", error="no_target")
        require(not self.config.exists(), "Resume created a file with no target")
        broken = b'{"enabled":'
        self.config.write_bytes(broken)
        for command in ("status", "pause", "resume", "toggle"):
            self.cli(command, error="invalid_config")
        require(self.config.read_bytes() == broken, "Damaged configuration was overwritten")
        missing = f"test.unavailable.{uuid.uuid4().hex}"
        self.write(missing, False)
        saved = self.config.read_bytes()
        for command in ("resume", "toggle", "apply"):
            self.cli(command, error="missing_source")
        require(self.config.read_bytes() == saved, "Unavailable target changed the configuration")
        current = self.cli()["current"]["id"]
        require(any(s["id"] == current for s in self.cli("list")), "Current input source missing from list")
        run(self.helper, "focus", missing, "--automatic", env=self.env, expected=76)
        self.write(current, False)
        require(self.cli("resume")["enabled"] and not self.cli("pause")["enabled"], "Pause/resume failed")
        saved = self.config.read_bytes()
        # An unreadable instance marker must not turn a failed toggle into
        # a committed change. A caller could otherwise retry and undo it.
        marker = self.config.with_name("gui.lock")
        marker.mkdir()
        try:
            self.cli("toggle", error="runtime_unavailable")
            require(self.config.read_bytes() == saved, "Failed toggle changed the configuration")
        finally:
            marker.rmdir()
        with ThreadPoolExecutor(max_workers=6) as pool:
            for batch in range(toggle_batches):
                try:
                    results = list(pool.map(self.cli, ["toggle"] * 6))
                except RuntimeError as error:
                    raise RuntimeError(f"Concurrent edit batch {batch + 1}: {error}") from None
                require(sum(r["enabled"] for r in results) == 3 and all(not r["running"] for r in results)
                        and self.config.read_bytes() == saved,
                        f"Concurrent edits lost state or started the GUI in batch {batch + 1}")
        return current

    def check_storage(self, current):
        # Exercise the shipping CLI on an older, permissive file. Preserve
        # unknown fields and allow the user to repair an oversized config.
        original = self.config.read_bytes()
        extra = {"future": {"items": [True, 13], "name": "テスト"}}
        self.config.write_text(json.dumps({**json.loads(original), **extra}))
        self.config.chmod(0o644)
        self.cli("resume")
        require(json.loads(self.config.read_bytes()) == {**json.loads(original), **extra, "enabled": True},
                "An edit dropped a setting written by a different version")
        for path in (self.config, self.config.with_name("config.lock")):
            require(stat.S_IMODE(path.stat().st_mode) == 0o600, "Settings must be private after an edit")
        identity = self.config.stat()
        require(self.cli("resume")["target"]["id"] == current, "Repeat save changed the target")
        unchanged = self.config.stat()
        require((identity.st_ino, identity.st_mtime_ns) == (unchanged.st_ino, unchanged.st_mtime_ns),
                "Repeat save rewrote the configuration")
        excessive = original + b" " * (64 * 1024)
        self.config.write_bytes(excessive)
        self.cli("status", error="invalid_config")
        self.cli("pause", error="invalid_config")
        require(self.config.read_bytes() == excessive, "Oversized configuration was overwritten")
        self.config.write_bytes(original)
        require(not self.cli()["enabled"], "Configuration could not be restored")

    def prepare_upgrade(self, source):
        # Use the old executable's own encoder to create the on-disk config.
        self.write(source, True)
        require(not self.cli("pause")["enabled"], "Old CLI failed to persist pause")
        self.link.symlink_to(self.binary)
        legacy = {"Label": "app.keypin", "ProgramArguments": [str(self.binary), "background"],
                  "RunAtLoad": True, "KeepAlive": {"SuccessfulExit": False},
                  "LimitLoadToSessionType": "Aqua", "CustomField": "preserve"}
        self.agent.write_bytes(plistlib.dumps(legacy, fmt=plistlib.FMT_BINARY))
        return legacy

    def snapshot(self, pid, state):
        if not self.log.exists():
            return None
        for line in reversed(self.log.read_bytes().split(b"\n")[:-1]):
            event = json.loads(line)
            snapshot = event.get("snapshot", {})
            if event["processID"] == pid and event["event"] == "runtime_changed":
                return snapshot if snapshot.get("state") == state else None
        return None

    def verify_start(self, pid, state="paused"):
        snapshot = wait_for(lambda: self.snapshot(pid, state), f"Missing GUI event for {state}")
        status = self.cli()
        require(status["running"] and status["state"] == state, "GUI and CLI disagree")
        require(status["enabled"] == snapshot["keepingEnabled"], "Incorrect GUI switch value")
        return status, snapshot

    @contextmanager
    def background(self):
        require(not self.cli()["running"], "Unexpected profile lock")
        process = subprocess.Popen([self.binary, "background"], env=self.env,
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        try:
            yield process.pid
            require(process.poll() is None, "Background GUI exited unexpectedly")
        finally:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=5)
        require(not self.cli()["running"], "Instance lock survived exit")

    def check_launchd(self):
        # One ephemeral test job. Neither install a login item nor address the real
        # app.keypin service. Launchd gets only the two temporary home overrides.
        domain = f"gui/{os.getuid()}"
        label = f"app.keypin.test.{uuid.uuid4().hex}"
        service = f"{domain}/{label}"
        plist = self.root / f"{label}.plist"
        plist.write_bytes(plistlib.dumps({"Label": label, "ProgramArguments": [str(self.binary), "background"],
                                          "EnvironmentVariables": self.overrides, "RunAtLoad": True,
                                          "LimitLoadToSessionType": "Aqua"}))

        def launched_pid():
            match = re.search(rb"(?m)^\s*pid = (\d+)$", run("/bin/launchctl", "print", service))
            return int(match[1]) if match else None

        require(not self.cli()["enabled"] and not self.cli()["running"], "Launchd check requires a paused profile")
        run("/bin/launchctl", "bootstrap", domain, plist)
        try:
            pid = wait_for(launched_pid, "Launchd did not start the test application")
            self.verify_start(pid)
        finally:
            run("/bin/launchctl", "bootout", service)
        wait_for(lambda: not self.cli()["running"], "Launchd did not stop the temporary GUI")
        require(subprocess.run(["/bin/launchctl", "print", service], capture_output=True, timeout=10).returncode != 0,
                "Temporary job remained registered")

    def check_restart(self, source, legacy, launchd):
        original = self.config.read_bytes()
        before = self.cli()
        require(json.loads(original) == {"sourceID": source, "enabled": False, "language": "ja",
                                        "onboardingCompleted": True}, "Previous settings lost during replacement")
        require(self.link.resolve(strict=True) == self.binary and not before["running"], "CLI link or lock changed")
        require(plistlib.loads(self.agent.read_bytes()) == legacy, "CLI unexpectedly migrated the login item")
        with self.background() as pid:
            status, _ = self.verify_start(pid)
            require(status["loginEnabled"] == before["loginEnabled"] and status["target"]["id"] == source,
                    "Login or target changed on launch")
            migrated = self.agent.read_bytes()
            require(migrated.startswith(b"bplist") and
                    plistlib.loads(migrated) == {**legacy, "AssociatedBundleIdentifiers": ["app.keypin"]},
                    "Login item migration did not preserve existing metadata")
        mtime = self.agent.stat().st_mtime_ns
        with self.background() as pid:
            self.verify_start(pid)
            require(self.agent.read_bytes() == migrated and self.agent.stat().st_mtime_ns == mtime,
                    "Restart rewrote the migrated login item")
        self.agent.unlink()
        if launchd:
            self.check_launchd()
        with self.background() as pid:
            status, _ = self.verify_start(pid)
            require(not status["loginEnabled"] and not self.agent.exists(), "Recreated a removed login item")
        require(self.config.read_bytes() == original and self.link.resolve(strict=True) == self.binary,
                "Restarts modified the on-disk configuration or CLI link")

    def check_runtime(self):
        # Keep a nonexistent target throughout this test. The GUI must never change
        # the system's input source, including when secure input ends mid-test.
        missing = f"test.unavailable.{uuid.uuid4().hex}"
        self.write(missing, True)
        with self.background() as pid:
            _, snapshot = self.verify_start(pid, "missing_source")
            for path in (self.config.with_name("gui.lock"), self.log):
                require(stat.S_IMODE(path.stat().st_mode) == 0o600, "Private runtime files must be owner-only")
            secure = snapshot["secureInput"]
            run(self.helper, "focus", missing, "--automatic", env=self.env, expected=75 if secure else 77)
            require(not self.cli("pause")["enabled"], "CLI pause failed while GUI was running")
            self.verify_start(pid)
            # A damaged config can appear while the panel is open. Wait for
            # the GUI's own timer to see it and verify recovery in the same PID.
            broken = b'{"enabled":'
            self.config.write_bytes(broken)
            damaged = wait_for(lambda: self.snapshot(pid, "error"), "GUI missed damaged configuration")
            require(damaged["configurationError"] and not damaged["keepingEnabled"],
                    "GUI did not stop after a read error")
            self.cli("toggle", error="invalid_config")
            require(self.config.read_bytes() == broken, "Damaged configuration changed before repair")
            self.write(missing, False)
            _, restored = self.verify_start(pid)
            require(not restored["configurationError"], "GUI did not recover after repair")
        return secure

    def check_secure_apply(self):
        # Only a current, already active source is eligible for this optional
        # probe. The caller must have observed secure input in the helper first.
        current = self.cli()["current"]["id"]
        self.write(current, False)
        require(self.cli()["current"]["id"] == current, "Input changed before secure-input check")
        self.cli("apply", error="secure_input")
        require(self.cli()["current"]["id"] == current, "Input changed during secure input")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=Path("build/KeyPin.app"))
    parser.add_argument("--previous", type=Path, help="Signed previous release with JSON CLI support")
    parser.add_argument("--launchd", action="store_true", help="Start and unload a temporary unique GUI job")
    parser.add_argument("--secure-apply", action="store_true", help="Verify apply refusal during existing secure input")
    parser.add_argument("--toggle-batches", type=int, default=1, help="Groups of six simultaneous CLI writers")
    args = parser.parse_args()
    if args.toggle_batches < 1:
        parser.error("--toggle-batches must be positive")
    with tempfile.TemporaryDirectory(prefix="keypin-e2e-") as directory:
        profile = Profile(Path(directory).resolve())
        current_build = profile.replace(args.app)
        source = profile.check_cli(args.toggle_batches)
        profile.check_storage(source)
        previous_build = profile.replace(args.previous, previous=True) if args.previous else None
        legacy = profile.prepare_upgrade(source)
        if args.previous:
            require(profile.replace(args.app) == current_build and previous_build != current_build,
                    "Expected two different builds")
        profile.check_restart(source, legacy, args.launchd)
        secure = profile.check_runtime()
        if args.secure_apply:
            require(secure, "This optional check requires existing secure input")
            profile.check_secure_apply()
    print(json.dumps({"passed": True, "macOS": platform.mac_ver()[0], "architecture": platform.machine(),
                      "previous": previous_build, "candidate": current_build, "concurrentToggles": 6 * args.toggle_batches,
                      "writersPerBatch": 6,
                      "migration": True, "restart": True, "launchd": args.launchd,
                      "privateFiles": True, "preservedUnknownFields": True, "idempotentSave": True,
                      "oversizedConfigPreserved": True, "failedTogglePreserved": True,
                      "guiObservedCLIPause": True, "recoveryAfterRepair": True,
                      "secureInputObserved": secure, "secureApplyRejected": True if args.secure_apply else None}))


if __name__ == "__main__":
    main()
