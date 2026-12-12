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

    private func fullyVisible(_ id: String) -> Bool {
        guard let view = controller.previewContentView, let window = view.window,
              let item = control(id) as? NSAccessibilityElementProtocol else { return false }
        let local = view.convert(window.convertFromScreen(item.accessibilityFrame()), from: nil)
        return !local.isEmpty && view.bounds.insetBy(dx: -1, dy: -1).contains(local)
    }

    /// Lazy lists can expose rows that are clipped by the viewport but
    /// still inside the panel. Check the scroll area, including both edges.
    private func visibleSource(_ id: String) -> Bool {
        guard let view = controller.previewContentView, fullyVisible("source-" + id) else { return false }
        let items = PreviewAccessibility.descendants(of: view)
        guard let row = items.first(where: { $0.accessibilityIdentifier?() == "source-" + id }),
              let scroll = items.first(where: {
                  let node: AnyObject = $0
                  return node.accessibilityRole?() == .scrollArea
              }) else { return false }
        return scroll.accessibilityFrame().insetBy(dx: -1, dy: -1).contains(row.accessibilityFrame())
    }

    private func press(_ id: String) async throws {
        try await expect("Missing or disabled \(id)") { control(id)?.isAccessibilityEnabled?() == true }
        guard control(id)?.accessibilityPerformPress?() == true else { throw Failure("Could not press \(id)") }
        print("Pressed \(id)")
        await Task.yield()
    }

    private var searchField: NSSearchField? {
        func field(in view: NSView) -> NSSearchField? {
            if let editor = view as? NSSearchField { return editor }
            return view.subviews.lazy.compactMap(field(in:)).first
        }
        return controller.previewContentView.flatMap(field(in:))
    }

    /// Use the hosted AppKit field and its normal notification path. This
    /// doesn't synthesize input events or require a foreground window.
    private func search(_ query: String) async throws {
        try await expect("Missing search field") { control("source-search") != nil }
        guard let editor = searchField else {
            throw Failure("Could not find AppKit editor")
        }
        editor.stringValue = query
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: editor)
        print("Search \(query)")
    }

    /// Once a search field is editing, AppKit routes arrows and Return
    /// through its field editor instead of the window key equivalents.
    private func searchCommand(_ command: Selector) throws {
        guard let field = searchField, let delegate = field.delegate,
              let editor = field.window?.fieldEditor(true, for: field) as? NSTextView,
              delegate.control?(field, textView: editor, doCommandBy: command) == true else {
            throw Failure("Unhandled search command \(command)")
        }
        print("Editor \(command)")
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

    private func reopen() async throws {
        guard controller.previewContentView != nil,
              !controller.previewPopover || controller.previewPresentation != nil else {
            throw Failure("No presentation to close")
        }
        let released = { [weak view = controller.previewContentView, weak popover = controller.previewPresentation] in
            view == nil && popover == nil
        }
        controller.closePreview()
        try await expect("Closed presentation retained its content or popover") {
            controller.previewContentView == nil && released()
        }
        controller.reopenPreview()
        print("Reopened panel")
    }

    /// Opt-in soak test. Sample the process after the replacement view is
    /// visible, at the same point in each cycle. No queries or source IDs
    /// are included in the memory measurements.
    private func reportFootprint(after cycle: Int) throws {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { throw Failure("Could not read preview footprint") }
        print("Footprint \(cycle) \(info.phys_footprint)")
        if CommandLine.arguments.contains("--heap-stats") {
            // Aggregate counts only. Allocator statistics can perturb the
            // footprint, so keep them out of ordinary preview measurements.
            var heap = malloc_statistics_t()
            malloc_zone_statistics(nil, &heap)
            print("Heap \(cycle) \(heap.size_in_use) \(heap.blocks_in_use) \(heap.size_allocated) \(NSApp.windows.count)")
        }
    }

    func run(_ state: String) async throws {
        let model = controller.model
        guard model.isPreview, controller.previewInBackground else { throw Failure("Isolated preview required") }
        switch state {
        case "language":
            try await press("toggle-search")
            try await search("ABC")
            try await expect("Language test did not filter results") { control("filter-count") != nil }
            let original = store.config.language
            for code in [original == "ja" ? "en" : "ja", original] {
                // Change the application's own in-memory preference while
                // the search editor is alive. The macOS language is untouched.
                model.setLanguage(code)
                try await expect("A localized control kept the previous language") {
                    guard let field = control("source-search"), let settings = control("settings") else { return false }
                    let searchTitle = field.accessibilityLabel?() ?? field.accessibilityTitle?()
                    let title = settings.accessibilityLabel?() ?? settings.accessibilityTitle?()
                    return store.config.language == code && L10n.languageCode == code
                        && searchTitle == L10n.text("ui.search") && title == L10n.text("ui.preferences")
                        && NSApp.mainMenu?.items.contains(where: { $0.submenu?.title == L10n.text("menu.edit") }) == true
                        && control("filter-count") != nil && control("source-demo.squirrel") == nil
                }
                print("Language \(code ?? "system")")
            }
            try await press("clear-source-filter")
            try await expect("Clearing failed after changing language") { control("source-demo.squirrel") != nil }
        case "lifecycle":
            let option = CommandLine.arguments.first { $0.hasPrefix("--cycles=") }
            guard let cycles = Int(option.map { String($0.dropFirst("--cycles=".count)) } ?? "3"),
                  (1...5000).contains(cycles) else { throw Failure("Expected 1 to 5000 cycles") }
            for cycle in 1...cycles {
                try await press("toggle-search")
                try await search("ABC")
                try await expect("Filter did not narrow the list") { control("filter-count") != nil }
                try await reopen()
                try await expect("Search survived closing the panel") {
                    control("source-demo.squirrel") != nil && control("source-search") == nil
                }
                if option != nil, cycle == 1 || cycle % 10 == 0 || cycle == cycles {
                    try reportFootprint(after: cycle)
                }
            }
            guard store.current.id == "demo.squirrel" else { throw Failure("Reopening applied a hidden result") }
        case "first-lifecycle":
            try await press("source-demo.abc")
            try await press("setup-next")
            try await press("setup-keep")
            try await expect("Draft was not ready") { !model.setupKeepEnabled }
            try await reopen()
            try await expect("Closing the panel lost the setup draft") {
                control("setup-keep") != nil && !model.setupKeepEnabled && model.setupSourceID == "demo.abc"
            }
            try await press("setup-back")
            try await expect("Reopened draft could not return to the picker") { control("source-demo.abc") != nil }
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
        case "many-200":
            try await search("extended 198")
            try await expect("Search did not narrow the catalog to the last row") {
                control("filter-count") != nil && control("source-demo.198") != nil
            }
            try await search("extended keyboard")
            try await expect("Expanding the filter hid the first result") { visibleSource("demo.1") }
            for (distance, row) in [(12, 13), (12, 25), (-8, 17)] {
                let command = distance > 0 ? #selector(NSResponder.moveDown(_:)) : #selector(NSResponder.moveUp(_:))
                for _ in 0..<abs(distance) {
                    try searchCommand(command)
                    try await Task.sleep(nanoseconds: 30_000_000)
                }
                try await expect("Keyboard navigation hid row \(row)") {
                    store.current.id == "demo.squirrel" && visibleSource("demo.\(row)")
                }
            }
            try searchCommand(#selector(NSResponder.insertNewline(_:)))
            try await expect("Return did not keep the visible source after clearing the filter") {
                store.current.id == "demo.17" && model.pinnedID == "demo.17"
                    && searchField?.stringValue == "" && visibleSource("demo.17")
            }
            try await search("ABC")
            try await expect("A second search did not find ABC") {
                control("filter-count") != nil && control("source-demo.abc") != nil
            }
            try searchCommand(#selector(NSResponder.cancelOperation(_:)))
            try await expect("Escape did not restore the selected row in the expanded list") {
                store.current.id == "demo.17" && searchField?.stringValue == "" && visibleSource("demo.17")
            }
        case "settings-logs":
            try await press("diagnostic-logs")
            try await expect("The log folder error and retry action must be visible together") {
                model.logFolder == .failed && fullyVisible(PreferencesView.logErrorID) && fullyVisible("diagnostic-logs")
            }
            try await press("diagnostic-logs")
            try await expect("Retry did not clear the log folder error") {
                control("diagnostic-folder-error") == nil && store.logRequests == 2 && model.logFolder == .idle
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
