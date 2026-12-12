#!/bin/bash
set -euo pipefail
[[ $# == 1 ]] || { echo 'Usage: embed-focus-helper.sh APP' >&2; exit 2; }
root="$(cd "$(dirname "$0")/.." && pwd)"
app="$1"
helper="$app/Contents/Helpers/KeyPin Focus Helper.app"
mkdir -p "$helper/Contents/MacOS"
preview="$(python3 - "$app/Contents/Info.plist" "$helper/Contents/Info.plist" <<'PY'
import plistlib,sys
with open(sys.argv[1], 'rb') as stream:
    main = plistlib.load(stream)
helper = {
    'CFBundleIdentifier': 'app.keypin.focus-helper',
    'CFBundleExecutable': 'keypin-focus',
    'CFBundleName': 'KeyPin Focus Helper',
    'CFBundlePackageType': 'APPL',
    'CFBundleShortVersionString': main['CFBundleShortVersionString'],
    'CFBundleVersion': main['CFBundleVersion'],
    'LSMinimumSystemVersion': main['LSMinimumSystemVersion'],
    'LSUIElement': True,
    'NSPrincipalClass': 'NSApplication',
}
print("yes" if main["CFBundleIdentifier"] == "app.keypin.preview" else "no")
# The helper never inherits updater keys from the parent.
with open(sys.argv[2], 'wb') as stream:
    plistlib.dump(helper, stream, sort_keys=False)
PY
)"

# Compile just the configuration reader, input catalog and focus request.
# The nested executable has no dependency on Sparkle or the SwiftUI panel.
case "${KEYPIN_ARCH:-$(uname -m)}" in
  universal) architectures=(arm64 x86_64) ;;
  arm64|x86_64) architectures=("${KEYPIN_ARCH:-$(uname -m)}") ;;
  *) echo 'Unsupported helper architecture' >&2; exit 2 ;;
esac
work="$(mktemp -d "${TMPDIR:-/tmp}/KeyPinFocus.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
sources=("$root/packaging/FocusMain.swift")
if [[ "$preview" == yes ]]; then
  sources+=(-D KEYPIN_PREVIEW)
else
  sources+=("$root/Sources/keypin/FocusHelper.swift" "$root/Sources/keypin/Config.swift" "$root/Sources/keypin/Catalog.swift")
fi
slices=()
for cpu in "${architectures[@]}"; do
  xcrun --sdk macosx swiftc -parse-as-library -Osize -whole-module-optimization -module-name KeyPinFocus \
    -target "$cpu-apple-macos13.0" -Xlinker -dead_strip "${sources[@]}" -o "$work/$cpu"
  slices+=("$work/$cpu")
done
if [[ "${#slices[@]}" == 1 ]]; then
  mv "${slices[0]}" "$helper/Contents/MacOS/keypin-focus"
else
  xcrun lipo -create "${slices[@]}" -output "$helper/Contents/MacOS/keypin-focus"
fi
