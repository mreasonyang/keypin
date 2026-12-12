#!/usr/bin/env python3
"""Exercise package.sh transaction behavior entirely inside temporary fixtures.

Swift and codesign are stubs. This is not native build, signing, or launch evidence.
"""

from pathlib import Path
import hashlib
import os
import shutil
import subprocess
import tempfile


APP_NAME = "KeyPin.app"
PHASES = ("success", "first-install", "universal", "missing-intel", "icon", "strip", "sign", "sign-downloader",
          "sign-helper", "verify", "missing-framework", "framework-copy", "rpath", "helper-embed", "helper-merge",
          "helper-sparkle", "helper-swiftui", "retire", "publish", "published-error")


def run_fixture(source: Path, base: Path, phase: str) -> None:
    fixture = base / phase
    shutil.copytree(source / "scripts", fixture / "scripts")
    tools = fixture / "fake-tools"
    tools.mkdir()
    shutil.copytree(source / "packaging", fixture / "packaging")
    shutil.copyfile(source / "LICENSE", fixture / "LICENSE")
    # Transaction fixtures contain text, not native binaries. Real slice parsing
    # and appcast eligibility are covered separately by test-distribution.py.
    (fixture / "scripts/macho.py").write_text('''import os
THIN, FAT = {}, {}
def architectures(data):
    return frozenset(("arm64", "x86_64")) if os.environ.get("KEYPIN_ARCH") == "universal" and os.environ["FAIL_PHASE"] != "missing-intel" else frozenset(("arm64",))
def minimum_system_versions(data):
    return {cpu: (13, 0, 0) for cpu in architectures(data)}
def version_tuple(value):
    return tuple(map(int, value.split("."))) + (0,)
''')
    (tools / "swift").write_text('''#!/bin/bash
set -euo pipefail
if [[ "$1" == "build" ]]; then
  echo "$*" > "$FIXTURE_ROOT/swift-build-arguments"
  if [[ " $* " == *" --show-bin-path "* ]]; then
    echo "$PWD/.build/custom-release"
  else
    mkdir -p .build/custom-release
    echo new-binary > .build/custom-release/keypin
    chmod +x .build/custom-release/keypin
    mkdir -p .build/checkouts/Sparkle
    echo 'Sparkle license fixture' > .build/checkouts/Sparkle/LICENSE
    if [[ "$FAIL_PHASE" != "missing-framework" ]]; then
      framework=.build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework
      mkdir -p "$framework/Versions/B/XPCServices/Installer.xpc" "$framework/Versions/B/XPCServices/Downloader.xpc" "$framework/Versions/B/Updater.app"
      echo framework > "$framework/Versions/B/Sparkle"
      echo autoupdate > "$framework/Versions/B/Autoupdate"
      ln -s B "$framework/Versions/Current"
      ln -s Versions/Current/Sparkle "$framework/Sparkle"
    fi
  fi
else
  [[ "$FAIL_PHASE" != "icon" ]] || exit 61
  echo icon > "$2"
fi
''')
    (tools / "codesign").write_text('''#!/bin/bash
set -euo pipefail
if [[ "$1" == "--verify" ]]; then
  [[ "$FAIL_PHASE" != "verify" ]] || exit 62
else
  [[ "$FAIL_PHASE" != "sign" ]] || exit 63
  [[ "$FAIL_PHASE" != "sign-downloader" || "$*" != *Downloader.xpc* ]] || exit 67
  [[ "$FAIL_PHASE" != "sign-helper" || "$*" != *"KeyPin Focus Helper.app"* ]] || exit 69
  echo "$*" >> "$FIXTURE_ROOT/sign-order"
fi
''')
    (tools / "otool").write_text('''#!/bin/bash
if [[ "$*" == *keypin-focus ]]; then
  if [[ "$FAIL_PHASE" == "helper-sparkle" ]]; then echo '@rpath/Sparkle.framework/Versions/B/Sparkle'; fi
  if [[ "$FAIL_PHASE" == "helper-swiftui" ]]; then echo '/System/Library/Frameworks/SwiftUI.framework/SwiftUI'; fi
elif [[ "$1" == -L ]]; then
  echo '@rpath/Sparkle.framework/Versions/B/Sparkle'
elif [[ "$FAIL_PHASE" != "rpath" ]]; then
  echo '         path @executable_path/../Frameworks (offset 12)'
fi
''')
    (tools / "xcrun").write_text('''#!/bin/bash
set -euo pipefail
if [[ "$1" == strip ]]; then
  [[ "$FAIL_PHASE" != "strip" ]] || exit 75
  [[ "$2" == -S && "$3" == -x && "$4" == *"/.keypin-stage."*"/Contents/MacOS/keypin" ]] || exit 76
elif [[ "$1" == lipo ]]; then
  [[ "$FAIL_PHASE" != "helper-merge" ]] || exit 71
  [[ "$2" == -create && "$5" == -output ]] || exit 72
  cat "$3" "$4" > "$6"
  chmod +x "$6"
else
  [[ "$1" == --sdk && "$2" == macosx && "$3" == swiftc ]] || exit 73
  [[ "$FAIL_PHASE" != "helper-embed" ]] || exit 70
  [[ "$*" == *"/packaging/FocusMain.swift"* && "$*" != *"Sparkle"* ]] || exit 74
  while [[ "$1" != -target ]]; do shift; done
  cpu="$2"
  while [[ "$1" != -o ]]; do shift; done
  echo "$cpu" > "$2"
  chmod +x "$2"
fi
''')
    (tools / "ditto").write_text('''#!/bin/bash
[[ "$FAIL_PHASE" != "framework-copy" ]] || exit 68
exec /usr/bin/ditto "$@"
''')
    (tools / "mv").write_text('''#!/bin/bash
set -euo pipefail
if [[ "$FAIL_PHASE" == "publish" && "$1" == *"/.keypin-stage."*"/$PACKAGE_APP_NAME" && "$2" == "$FIXTURE_ROOT/build/$PACKAGE_APP_NAME" && ! -e "$FIXTURE_ROOT/failed-once" ]]; then
  touch "$FIXTURE_ROOT/failed-once"
  exit 64
fi
if [[ "$FAIL_PHASE" == "retire" && "$1" == "$FIXTURE_ROOT/build/$PACKAGE_APP_NAME" && "$2" == *"/replaced.app" && ! -e "$FIXTURE_ROOT/failed-once" ]]; then
  touch "$FIXTURE_ROOT/failed-once"
  exit 65
fi
if [[ "$FAIL_PHASE" == "published-error" && "$1" == *"/.keypin-stage."*"/$PACKAGE_APP_NAME" && "$2" == "$FIXTURE_ROOT/build/$PACKAGE_APP_NAME" && ! -e "$FIXTURE_ROOT/failed-once" ]]; then
  /bin/mv "$@"
  touch "$FIXTURE_ROOT/failed-once"
  exit 66
fi
exec /bin/mv "$@"
''')
    for tool in tools.iterdir():
        tool.chmod(0o755)
    app = fixture / "build" / APP_NAME
    if phase != "first-install":
        app.mkdir(parents=True)
        (app / "current-marker").write_bytes(b"current app bytes")
    home = fixture / "home"
    command = home / ".local/bin/keypin"
    command.parent.mkdir(parents=True)
    command.write_bytes(b"user owned command")
    before = hashlib.sha256(command.read_bytes()).hexdigest()
    env = os.environ.copy()
    env.update(
        PATH=str(tools) + ":" + env["PATH"],
        FAIL_PHASE=phase,
        FIXTURE_ROOT=str(fixture),
        PACKAGE_APP_NAME=APP_NAME,
        KEYPIN_PACKAGE_MODE="development",
        KEYPIN_ARCH="universal" if phase in ("universal", "missing-intel", "helper-merge") else "arm64",
        SPARKLE_PUBLIC_KEY="",
    )
    result = subprocess.run(
        ["/bin/bash", str(fixture / "scripts/package.sh")],
        env=env, text=True, capture_output=True,
    )
    assert not command.is_symlink(), phase
    assert hashlib.sha256(command.read_bytes()).hexdigest() == before, phase
    if phase in ("success", "first-install", "universal"):
        assert result.returncode == 0, result.stderr
        assert (app / "Contents/MacOS/keypin").read_text() == "new-binary\n"
        helper = app / "Contents/Helpers/KeyPin Focus Helper.app/Contents/MacOS/keypin-focus"
        targets = ["arm64-apple-macos13.0"]
        if phase == "universal":
            targets.append("x86_64-apple-macos13.0")
        assert helper.read_text().splitlines() == targets, phase
        assert (app / "Contents/Resources/LICENSE").read_bytes() == (source / "LICENSE").read_bytes()
        assert (app / "Contents/Resources/Sparkle-LICENSE").read_text() == "Sparkle license fixture\n"
        assert (app / "Contents/Frameworks/Sparkle.framework/Versions/Current").is_symlink()
        signs = (fixture / "sign-order").read_text().splitlines()
        assert len(signs) == 7, signs
        assert all(name in line for name, line in zip(("Installer.xpc", "Downloader.xpc", "Autoupdate", "Updater.app", "Sparkle.framework", "KeyPin Focus Helper.app", "KeyPin.app"), signs))
        assert "--preserve-metadata=entitlements" in signs[1]
        assert all("--deep" not in line for line in signs)
        assert not (app / "current-marker").exists()
        if phase == "universal":
            assert "--arch arm64 --arch x86_64" in (fixture / "swift-build-arguments").read_text()
    else:
        assert result.returncode != 0, phase
        assert (app / "current-marker").read_bytes() == b"current app bytes", phase
        assert not (app / "Contents/MacOS/keypin").exists(), phase
    assert list((fixture / "build").iterdir()) == [app], phase
    print(f"PASS {phase}: exit={result.returncode}; user command preserved; only current app remains")


def main() -> None:
    source = Path(__file__).resolve().parent.parent
    base = Path(tempfile.mkdtemp(prefix="keypin-package-transaction-"))
    print("ISOLATED FIXTURE ONLY: Swift and codesign are stubbed; this does not verify a real release.")
    try:
        for phase in PHASES:
            run_fixture(source, base, phase)
    except BaseException:
        print(f"Failed fixture retained for inspection: {base}")
        raise
    else:
        shutil.rmtree(base)
    print(f"PASS: {len(PHASES)} scenarios. Only temporary fixture files were modified.")


if __name__ == "__main__":
    main()
