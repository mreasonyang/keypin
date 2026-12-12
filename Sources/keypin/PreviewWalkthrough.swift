#if DEBUG
import AppKit
import Carbon

/// Exercise controls on the actual hosted panel. Each lookup starts from the
/// preview's own view after layout, never the system-wide accessibility tree.
/// All actions use the existing in-memory preview services.
@MainActor
struct PreviewWalkthrough {
    let controller: AppController
    let store: Preview.Store

    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ message: String) { description = message }
    }

    private func expect(_ description: String, _ check: () -> Bool) async throws {
        for _ in 0..<100 {
            if check() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        throw Failure(description)
    }

    private func control(_ id: String) -> AnyObject? {
        guard let view = controller.previewContentView, view.window?.isVisible == true else { return nil }
        view.layoutSubtreeIfNeeded()
        return PreviewAccessibility.descendants(of: view).first { $0.accessibilityIdentifier?() == id }
    }

    private func press(_ id: String) async throws {
        try await expect("Missing or disabled \(id)") { control(id)?.isAccessibilityEnabled?() == true }
        guard control(id)?.accessibilityPerformPress?() == true else { throw Failure("Could not press \(id)") }
        print("Pressed \(id)")
        await Task.yield()
    }

    /// Use the hosted AppKit field and its normal notification path. This
    /// doesn't synthesize input events or require a foreground window.
    private func search(_ query: String) async throws {
        func field(in view: NSView) -> NSSearchField? {
            if let editor = view as? NSSearchField { return editor }
            return view.subviews.lazy.compactMap(field(in:)).first
        }
        try await expect("Missing search field") { control("source-search") != nil }
        guard let view = controller.previewContentView, let editor = field(in: view) else {
            throw Failure("Could not find AppKit editor")
        }
        editor.stringValue = query
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: editor)
        print("Search \(query)")
    }

    /// Ask this window's responder chain to resolve its own key equivalents.
    /// Do not post events to the application queue or to the system.
    private func shortcut(_ text: String, _ code: Int, _ modifiers: NSEvent.ModifierFlags = .command) throws {
        guard let window = controller.previewContentView?.window,
              let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                          context: nil, characters: text, charactersIgnoringModifiers: text,
                                          isARepeat: false, keyCode: UInt16(code)),
              window.performKeyEquivalent(with: event) else { throw Failure("Unhandled shortcut \(code)") }
        print("Shortcut \(code) flags \(modifiers.rawValue)")
    }

    func run(_ state: String) async throws {
        let model = controller.model
        guard model.isPreview, controller.previewInBackground else { throw Failure("Isolated preview required") }
        switch state {
        case "keys":
            try await expect("Picker did not open") { control("keeping-enabled") != nil }
            try shortcut("f", kVK_ANSI_F)
            try await search("no-match")
            try await expect("No results action did not appear") { control("clear-no-results") != nil }
            try shortcut("\u{1B}", kVK_Escape, [])
            try await expect("Escape did not restore the list") {
                control("source-demo.squirrel") != nil && control("source-search") != nil
            }
            try shortcut("\u{1B}", kVK_Escape, [])
            try await expect("Escape did not close the search bar") { control("source-search") == nil }
            try shortcut("f", kVK_ANSI_F)
            try await search("ABC")
            try await expect("Filter was not applied") { control("filter-count") != nil }
            try shortcut("\r", kVK_Return, [])
            try await expect("Return did not apply the visible match") { store.current.id == "demo.abc" }
            try await expect("Selection did not close search") { control("source-search") == nil }
            try shortcut("\u{F701}", kVK_DownArrow, [])
            await Task.yield()
            guard store.current.id == "demo.abc" else { throw Failure("Browsing switched the source") }
            try shortcut("\r", kVK_Return, [])
            try await expect("Return did not apply the next row") { store.current.id == "demo.squirrel" }
            try shortcut("p", kVK_ANSI_P, [.command, .shift])
            try await expect("Pause shortcut did not apply") { !store.config.enabled }
            try shortcut(",", kVK_ANSI_Comma)
            try await expect("Settings shortcut did not open preferences") { control("language") != nil }
            try shortcut("\u{F702}", kVK_LeftArrow)
            try await expect("Back shortcut did not return to the picker") { control("settings") != nil }
        case "first-keys":
            try await expect("Setup did not open") { control("setup-next") != nil }
            try shortcut("\u{F700}", kVK_UpArrow, [])
            await Task.yield()
            try shortcut("\r", kVK_Return, [])
            try await expect("Return did not confirm the highlighted row") {
                control("setup-back") != nil && !store.config.onboardingCompleted && model.setupSourceID == "demo.abc"
            }
            try shortcut("\r", kVK_Return, [])
            try await expect("Return did not save the selected source") {
                control("keeping-enabled") != nil && store.config.enabled && store.current.id == "demo.abc"
            }
        case "active":
            try await press("keeping-enabled")
            try await expect("Pause changed the input source") { !store.config.enabled && store.current.id == "demo.squirrel" }
            try await press("source-demo.abc")
            try await expect("Choosing ABC did not resume") { store.config.enabled && store.current.id == "demo.abc" }
            try await press("toggle-search")
            try await expect("Search did not open") { control("source-search") != nil }
            try await press("toggle-search")
            try await expect("Search did not close") { control("source-search") == nil }
            try await press("settings")
            try await press("keeping-help")
            try await expect("Shortcuts did not expand") { control("shortcut-list") != nil }
            try await press("keeping-help")
            try await expect("Shortcuts did not close") { control("shortcut-list") == nil }
            try await press("login-enabled")
            try await expect("Login setting did not change") { !store.login }
            try await press("about")
            try await expect("About did not open") { control("about-version") != nil }
            try await press("back")
            try await expect("About did not return to settings") { control("language") != nil }
            try await press("back")
            try await expect("Settings did not return to the picker") { control("keeping-enabled") != nil }
        case "many":
            try await search("no-match")
            try await press("clear-no-results")
            try await expect("Clearing did not restore the list") { control("source-demo.abc") != nil }
            try await search("ＡＢＣ")
            try await expect("Width-insensitive filtering failed") {
                control("source-demo.abc") != nil && control("source-demo.squirrel") == nil
            }
            try await press("clear-source-filter")
            try await expect("Clear action did not restore all rows") { control("source-demo.squirrel") != nil }
            try await search("demo.abc")
            try await expect("Search by source ID failed") { control("filter-count") != nil }
            try await press("source-demo.abc")
            try await expect("Choosing a match did not clear the filter") {
                store.current.id == "demo.abc" && control("source-demo.squirrel") != nil
            }
        case "settings":
            try await press("diagnostic-metadata")
            try await expect("Diagnostic preference was not saved") { store.diagnosticMetadataEnabled }
            try await press("setup-reopen")
            try await press("source-demo.abc")
            try await press("setup-skip")
            try await expect("Cancel did not return to settings with the original source") {
                control("diagnostic-metadata") != nil && store.config.sourceID == "demo.squirrel"
            }
        case "first":
            try await press("source-demo.abc")
            try await expect("Draft was not selected") { model.setupSourceID == "demo.abc" }
            try await press("setup-next")
            try await press("setup-keep")
            try await expect("Draft disabled state missing") { !model.setupKeepEnabled }
            try await press("setup-login")
            try await press("setup-back")
            try await expect("Back changed the saved settings") {
                control("source-demo.abc") != nil && !store.config.onboardingCompleted && !store.login
            }
            try await press("setup-next")
            try await expect("Draft did not survive back navigation") {
                control("setup-keep") != nil && !model.setupKeepEnabled && model.setupLoginRequested == true
            }
            try await press("setup-next")
            try await expect("Save without switching did not honor the draft") {
                store.config.sourceID == "demo.abc" && !store.config.enabled && store.config.onboardingCompleted
                    && store.current.id == "demo.squirrel" && store.login && control("keeping-enabled") != nil
            }
        case "first-refresh":
            try await expect("An empty catalog must disable Continue") {
                control("setup-next")?.isAccessibilityEnabled?() == false && store.pendingChoices != nil
            }
            try await press("setup-refresh")
            try await expect("Refresh did not find the current source") { control("source-demo.squirrel") != nil }
            try await press("setup-next")
            try await expect("The current source did not reach confirmation") { control("setup-target") != nil }
        case "first-source-gone":
            try await press("setup-next")
            try await expect("Removed source could still be submitted") {
                control("setup-back") != nil && control("setup-next")?.isAccessibilityEnabled?() == false
            }
            try await press("setup-back")
            try await press("setup-refresh")
            try await press("source-demo.squirrel")
            try await press("setup-next")
            try await expect("Restored source did not enable confirmation") {
                control("setup-back") != nil && model.canFinishSetup
            }
        case "first-save-retry":
            try await press("setup-next")
            try await expect("Did not confirm the current source") { control("setup-keep") != nil }
            try await press("setup-next")
            try await expect("Save failure lost the draft") {
                control("notice-save") != nil && model.setupSourceID == "demo.squirrel" && !store.config.onboardingCompleted
            }
            try await press("setup-next")
            try await expect("Retry did not finish setup") { control("keeping-enabled") != nil && store.config.enabled }
        case "retry-success":
            try await press("notice-action-input")
            try await expect("Retry did not restore the source") {
                store.current.id == "demo.squirrel" && control("notice-input") == nil
            }
        case "delayed-switch":
            try await press("source-demo.abc")
            try await expect("No switch in progress") { model.runtimeState == .switching }
            try await press("keeping-enabled")
            try await expect("Pausing left a switch in progress") {
                model.runtimeState == .paused && !store.switching && store.current.id == "demo.squirrel"
            }
        case "secure":
            try await press("keeping-enabled")
            try await expect("Cannot pause during secure input") { model.runtimeState == .paused }
            try await press("keeping-enabled")
            try await expect("Resume must wait for secure input to end") {
                model.runtimeState == .secureInput && store.current.id == "demo.abc" && store.config.sourceID == "demo.squirrel"
            }
        case "long-error":
            try await press("notice-details-input")
            try await expect("Full error is not scrollable") { control("panel-overflow") != nil }
            try await press("notice-details-input")
            try await expect("Error did not collapse") { control("panel-overflow") == nil }
        case "about-update-ready":
            try await press("automatic-update-checks")
            try await press("automatic-update-downloads")
            try await expect("Automatic downloads did not turn on") {
                controller.previewUpdates?.automaticallyDownloadsUpdates == true
            }
            try await press("check-updates")
            try await expect("Missing available version") { controller.previewUpdates?.pendingUpdateVersion != nil }
            try await press("back")
            try await expect("Missing settings after update check") { control("about") != nil }
            try await press("back")
            try await press("review-available-update")
            try await expect("Update reminder did not clear") {
                controller.previewUpdates?.pendingUpdateVersion == nil && control("review-available-update") == nil
            }
        default:
            throw Failure("Unsupported scenario")
        }
    }
}
#endif
