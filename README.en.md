# KeyPin

[中文](README.md) · **English**

**Keep your Mac locked to your chosen input source across apps.**

KeyPin is a lightweight macOS menu bar utility that helps keep your preferred input source active across apps. When switching between applications—such as moving between code editors, terminals, browsers, and chats—KeyPin detects input source changes and attempts to switch back to your designated target, reducing accidental language switches.

> **Requires macOS 13 or later.** The Universal download runs on Apple silicon and Intel Macs. The interface is available in Simplified Chinese, Traditional Chinese, English, Japanese, and Korean.

[Website](https://keypin.kyun.si) · [Releases and Downloads](https://github.com/mreasonyang/keypin/releases) · [Report an Issue](https://github.com/mreasonyang/keypin/issues)

## Usage

### Menu Bar Interaction

1. **On first launch**, click “Use Current Source” or choose another source and click “Continue”. Confirm whether to pin it now and launch at login. Choose “Set up later” to skip.
2. **For everyday use**, click the input source icon in the menu bar. The switch controls pinning, and the list shows the sources available on your Mac.

| Goal | Action | Details |
| --- | --- | --- |
| **Pin an input source** | Click a source in the list | Switches to it and turns pinning on, even when paused |
| **Switch sources freely** | Turn off “Pin input source” | Leaves your current source unchanged and remembers your choice |
| **Resume pinning** | Turn the switch back on | Returns to the saved source. If you’ve never picked one, the panel shows which current source it will pin |
| **Quickly pause or resume** | Option-click the menu bar icon or press ⇧⌘P in the main panel | Option-click requires completed setup and an available saved source |
| **Search input sources** | Click the magnifying glass or press ⌘F and enter a name or source ID. Search is always visible for more than six sources | Move with ↑ ↓, confirm with Return and clear the search with Esc |
| **Start automatically on login** | Turn on “Launch at login” in Settings | Automatically launches when you log in to your Mac session and stays in the menu bar |
| **Change interface language** | Select your language in Settings | Supports 5 built-in languages |
| **Quit application** | Click “Quit KeyPin” at the bottom of the main panel or press ⌘Q | Closing the main window leaves KeyPin running in the menu bar |

### Icon and Status Feedback

- **The menu bar icon** shows the input source macOS is using. It falls back to a keyboard glyph when artwork is missing and dims when paused. Hover to see the status and available shortcut.
- **The gold pin** marks your target. “Current” marks the source macOS is using. These can be on different rows during a switch. Pausing hides the pin and keeps your saved choice visible below the switch.
- Search highlights matching text and shows the source ID when it explains a match. Closing the window or popover clears the search.
- **Conflict backoff**: Repeated switching within one app temporarily pauses automatic keeping and shows a retry prompt, limiting input-source and focus contention. Persistent conflicts extend the pause; switching apps or explicitly retrying resumes keeping.

For detailed panel mechanics, onboarding flows, and state definitions, see the [Interface and Behavior Reference](docs/behavior.md) (in Chinese).

## Installation

### Using Homebrew

```sh
brew install --cask mreasonyang/taps/keypin
open -a KeyPin
```

The maintainer's [Homebrew tap](https://github.com/mreasonyang/homebrew-taps) installs the signed, notarized Universal app and provides the `keypin` command. Open the app to choose your input source and launch-at-login preference.

Use in-app updates or run `brew update && brew upgrade --cask mreasonyang/taps/keypin`. If you manually installed an identical copy of the current official release, use `brew install --cask --adopt mreasonyang/taps/keypin` to adopt it.

Before uninstalling, turn off launch at login in Settings (or run `keypin uninstall`), then run `brew uninstall --cask mreasonyang/taps/keypin`. Preferences and diagnostic logs are preserved. To also remove those files and the login agent, use `brew uninstall --cask --zap mreasonyang/taps/keypin`.

### Using a Pre-built App Bundle

Download the Universal DMG directly from GitHub Releases using the [website](https://keypin.kyun.si). The same installer supports Apple silicon and Intel Macs. Open the DMG and drag `KeyPin.app` to the `Applications` shortcut, then:

1. Move the app to its permanent location (such as `/Applications`) before opening it. If you plan to enable launch at login, settle the app location first.
2. Double-click to launch.

> [!NOTE]
> Official releases are built, Developer ID signed, and notarized by GitHub Actions before publication. If no official release is available yet, wait for publication or build from source. Actions artifacts labeled development and default local builds are ad-hoc signed; they do not establish notarization or real-device acceptance.

### In-App Updates

Open Settings > About and choose Check for Updates. Sparkle checks GitHub Releases, downloads a new version, and handles installation and relaunch. Automatic checks and automatic downloading/installation are off by default and can be enabled separately in About. Updates preserve your input-source configuration and launch-at-login setting.

The login item is associated with the KeyPin app name. The first launch after upgrading adds this association to legacy login items while preserving their enabled state.

Local development builds without an update public key show updates as unavailable. Version 0.0.14 and earlier cannot install updates in-app; manually install the first official version that includes automatic updates.

### Building from Source

Requires Xcode / Swift with the **macOS 26 SDK**:

```sh
./scripts/package.sh
open ./build/KeyPin.app
```

The compiled application is generated at `build/KeyPin.app`. Manual use does not require installing the CLI wrapper or enabling launch at login.

## Command Line

KeyPin includes a built-in CLI inside the app bundle. Before configuring a convenient user command in your PATH, you can invoke it directly from the bundle:

```sh
"./build/KeyPin.app/Contents/MacOS/keypin" list
"./build/KeyPin.app/Contents/MacOS/keypin" status --json
```

### Initial CLI Setup

Homebrew already provides the `keypin` command, so you can use the commands below directly and enable launch at login in the app's Settings if desired. For a manually installed app, follow these steps to set up the CLI entry point.

To invoke `keypin` directly from your shell as a user command, find your desired input source ID via `list` above, then run `install` from the application bundle (example using a common input source ID):

```sh
# Replace com.apple.keylayout.ABC with an actual ID from your list output
"./build/KeyPin.app/Contents/MacOS/keypin" install "com.apple.keylayout.ABC"
```

> [!NOTE]
> The `install` command **saves the target source, enables keeping, registers the current user's login item, and creates a user-level symlink at `~/.local/bin/keypin`**.
> It operates strictly within your user profile and does not modify system directories or change your shell `PATH`; ensure `~/.local/bin` is in your `PATH`, or call the binary with its full path.

### Command Reference

After `keypin` is available in your shell, common commands include:

| Command | Description |
| --- | --- |
| `keypin status` | Show runtime status (active source, pinned target, keep state) |
| `keypin list` | List all available input source IDs and localized names |
| `keypin pause` | Pause keeping without changing the current source or forgetting the target |
| `keypin resume` | Save intent to resume keeping (does not spawn GUI if stopped) |
| `keypin toggle` | Toggle keeping state on or off |
| `keypin set <id>` | Save target and switch once, preserving the existing keeping switch |
| `keypin apply` | Attempt to switch back to the saved target again (subject to system and secure input constraints) |
| `keypin open` | Open the main application window |
| `keypin install <id>` | Save target, enable keeping, register login item, and link CLI command |
| `keypin uninstall` | Unregister login item and stop background agent (preserves config and CLI link) |

### Scripting and Automation

Every command except `help` accepts the `--json` flag (e.g. `keypin status --json`).

In `--json` mode:

- Exit code is `0` on success, `1` on failure.
- Standard output receives a single JSON object.
- `list --json` returns a `sources` array on success; other status and mutation commands return a `status` object on success; failures return an `error` object with machine-readable `code` and `message`.
- Automation scripts should check `ok` and `error.code`, rather than parsing human-readable localized text.

For full command arguments, JSON schemas, error codes, and paths, see the [CLI and Configuration Reference](docs/cli.md) (in Chinese).

## Privacy and Data

- **Local Diagnostics**: Open `~/Library/Logs/KeyPin/` from Settings. Basic logs contain states, observed durations and fixed error codes. App identifiers are off by default and require explicit opt-in. No keystrokes, typed text or window titles are recorded or actively uploaded. Logs expire after 7 days with hourly cleanup while running, are capped at 1.5 MiB, and emit at most 60 records per rolling minute per GUI process. See [diagnostic details](docs/diagnostics.md) (in Chinese).

- **Completely On-Device**: KeyPin requires no account. All input switching, enforcement, and preferences remain strictly on your Mac.
- **Update Connections**: Official builds contact GitHub and its asset delivery services when you request an update check or enable automatic checks. Sparkle verifies update signatures. System profiling is disabled, and KeyPin does not upload typed text or input-source configuration. Local builds without an update public key do not start the update service.
- **Configuration Storage**: User preferences are saved in JSON format at:

  ```
  ~/Library/Application Support/KeyPin/config.json
  ```

  This stores the target source ID, keeping state, language preference, and onboarding completion. KeyPin uses a cross-process lock and atomic replacement, preserving unknown settings from other versions. New settings directories use mode `0700`. Saved configurations and locks use `0600`. KeyPin leaves unreadable files and files larger than 64 KiB untouched so you can repair them and retry.

## Compatibility and Limitations

- **System Input Sources**: KeyPin only operates on input sources currently enabled in macOS System Settings > Keyboard. If a target is removed from macOS, KeyPin flags it as missing and prompts you to select another.
- **Secure Input**: When macOS activates Secure Input (e.g. password fields), KeyPin pauses automatic switching until the secure context ends.
- **CJK and Vietnamese Input Sources**: Switching these input sources uses an isolated, lightweight focus helper. Because third-party apps handle focus transitions differently, typing behavior in complex apps should be verified in real-world use.

## Development and Contributing

For instructions on running tests, packaging validation, localization linting, and isolated preview modes, refer to the [Development Guide](CONTRIBUTING.md) (in Chinese).

When [reporting issues](https://github.com/mreasonyang/keypin/issues), please include:

- macOS version and KeyPin version
- The input source ID or name
- The affected application
- Clear steps to reproduce the issue

## License

This project is licensed under the [MIT License](LICENSE). The Sparkle update framework has its own license; its notices are included in the app bundle. See the [Release Guide](docs/releasing.md) (in Chinese) for the release process and maintainer setup.
