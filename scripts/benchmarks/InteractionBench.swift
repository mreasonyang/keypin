import AppKit
import Carbon
import SwiftUI

/// Time the hosted AppKit/SwiftUI control path on synthetic data. Stay in the
/// background. Never send key events to the system, read other windows, use
/// a real TIS source, or change a real preference.
@MainActor
enum InteractionBench {
    private final class DataSource {
        let items: [InputChoice]
        var config = Config(sourceID: "demo.squirrel", enabled: true, language: "zh-Hans", onboardingCompleted: true)
        var live = "demo.squirrel"
        var changes = 0

        init(count: Int) {
            let basic = [InputChoice(id: "demo.abc", name: "ABC"),
                         InputChoice(id: "demo.squirrel", name: "鼠须管 · 简体中文")]
            items = basic + (1..<(count - 1)).map {
                InputChoice(id: "demo.\($0)", name: "\($0) · Extended Keyboard Input Source — Long Name")
            }
        }

        func services() -> AppServices {
            AppServices(
                load: { self.config }, save: { self.config = $0 }, choices: { self.items },
                current: {
                    guard let item = self.items.first(where: { $0.id == self.live }) else {
                        InteractionBench.fail("Unknown active source")
                    }
                    return item
                },
                loginEnabled: { false }, setLogin: { _ in InteractionBench.fail("Unexpected login edit") },
                apply: { done in
                    guard let id = self.config.sourceID else { InteractionBench.fail("No source to apply") }
                    self.live = id
                    self.changes += 1
                    done(.success)
                })
        }
    }

    nonisolated private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data(("Interaction: " + message + "\n").utf8))
        exit(1)
    }

    static func run(windowCount: Int? = nil) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: .aqua)
        DispatchQueue.main.async {
            Task { @MainActor in
                do {
                    let report = try await exercise(windowCount: windowCount)
                    FileHandle.standardOutput.write(report)
                    exit(0)
                } catch { fail(error.localizedDescription) }
            }
        }
        app.run()
    }

    private static func field(in view: NSView) -> NSSearchField? {
        if let editor = view as? NSSearchField { return editor }
        for child in view.subviews {
            if let value = field(in: child) { return value }
        }
        return nil
    }

    /// Only traverse the controls of the window created by this benchmark.
    /// Queries run between timed blocks, outside the CPU samples.
    private static func bounds(_ id: String?, in view: NSView) -> CGRect? {
        view.layoutSubtreeIfNeeded()
        guard let window = view.window else { return nil }
        func find(_ element: Any, depth: Int) -> CGRect? {
            guard depth < 40, let item = element as? NSAccessibilityElementProtocol else { return nil }
            let node: AnyObject = item
            let matches = id.map { item.accessibilityIdentifier?() == $0 } ?? (node.accessibilityRole?() == .scrollArea)
            if matches {
                return view.convert(window.convertFromScreen(item.accessibilityFrame()), from: nil)
            }
            for child in node.accessibilityChildren?() ?? [] {
                if let box = find(child, depth: depth + 1) { return box }
            }
            return nil
        }
        return find(view, depth: 0)
    }

    private static func processCPU() -> Double { Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)) / 1_000_000 }

    private static func exercise(windowCount: Int?) async throws -> Data {
        let readyCPU = processCPU()
        let source = DataSource(count: windowCount ?? 200)
        let model = AppModel(services: source.services(), isPreview: true)
        model.start()
        let updates = UpdateViewModel(info: AppBuildInfo(bundle: Bundle.main), isPreview: true)
        let modelCPU = processCPU()
        let host = NSHostingController(rootView: Panel(model: model, updates: updates, inWindow: true))
        if #available(macOS 13.3, *) { host.safeAreaRegions = [] }
        host.sizingOptions = [.minSize, .intrinsicContentSize, .maxSize]
        let window = NSWindow(contentViewController: host)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.isReleasedWhenClosed = false
        window.center()
        window.orderBack(nil)
        defer { window.close() }
        let view = host.view
        if windowCount != nil {
            return try await measureWindow(view, window, model, source, readyCPU, modelCPU)
        }
        return try await measureControls(view, window, model, source)
    }

    private static func measureWindow(
        _ view: NSView, _ window: NSWindow, _ model: AppModel,
        _ source: DataSource, _ readyCPU: Double, _ modelCPU: Double
    ) async throws -> Data {
        view.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        let openedCPU = processCPU()
        // Let deferred AppKit work finish before invoking the same local
        // content-view snapshot API used by the preview. The scheduler wait
        // does not contribute to the CPU clock.
        try await Task.sleep(nanoseconds: 300_000_000)
        view.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        guard window.isVisible, model.isPreview, model.sources.count == source.items.count,
            view.bounds.width == 388, view.bounds.height >= 100, view.bounds.height <= 580
        else {
            fail("Invalid presentation dimensions")
        }
        let paintCPU = processCPU()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { fail("No image") }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let snapshotCPU = processCPU()
        guard bitmap.pixelsWide >= Int(view.bounds.width), bitmap.pixelsHigh >= Int(view.bounds.height),
            source.changes == 0
        else { fail("Missing native panel snapshot") }
        let metrics: [String: Double] = [
            "startup": readyCPU, "model": modelCPU - readyCPU,
            "openAndLayout": openedCPU - modelCPU, "deferred": paintCPU - openedCPU,
            "snapshot": snapshotCPU - paintCPU, "throughSnapshot": snapshotCPU,
            "presentation": paintCPU - modelCPU,
        ]
        let result: [String: Any] = [
            "cpuMs": metrics, "windowWidth": view.bounds.width, "windowHeight": view.bounds.height,
            "sourceCount": model.sources.count,
        ]
        return try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
    }

    private static func measureControls(
        _ view: NSView, _ window: NSWindow, _ model: AppModel,
        _ source: DataSource
    ) async throws -> Data {
        DispatchQueue.global(qos: .userInitiated).async {
            var response: CFTypeRef?
            _ = AXUIElementCopyAttributeValue(
                AXUIElementCreateApplication(getpid()),
                kAXWindowsAttribute as CFString, &response)
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        view.layoutSubtreeIfNeeded()
        guard window.isVisible, model.isPreview, model.sources.count == 200, view.bounds.width == 388,
            field(in: view) != nil, bounds("source-search", in: view) != nil
        else {
            fail("Missing 200-item native picker")
        }
        let size = view.bounds.size
        let settleDelay: UInt64 = 30_000_000
        func settle() async throws {
            await Task.yield()
            try await Task.sleep(nanoseconds: settleDelay)
            view.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            guard view.bounds.size == size else { fail("Layout shifted during the interaction") }
        }
        var editor: NSSearchField {
            guard let current = field(in: view), current.window === window else { fail("Lost the hosted field") }
            return current
        }
        func edit(_ text: String) {
            let input = editor
            input.stringValue = text
            NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: input)
        }
        func key(_ text: String, _ code: Int) {
            guard
                let event = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil,
                    characters: text, charactersIgnoringModifiers: text,
                    isARepeat: false, keyCode: UInt16(code)),
                window.performKeyEquivalent(with: event)
            else { fail("Unhandled local key equivalent \(code)") }
        }

        // Only the optional separate capture run sets this directory.
        let snapshots = ProcessInfo.processInfo.environment["KEYPIN_BENCH_VIEW"]
        func capture(_ checkpoint: String) throws {
            guard let snapshots else { return }
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { fail("No bitmap") }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            guard let png = bitmap.representation(using: .png, properties: [:]) else { fail("No PNG") }
            let url = URL(fileURLWithPath: snapshots).appendingPathComponent(checkpoint + ".png")
            try png.write(to: url, options: .atomic)
        }

        var observations = [String: Bool]()
        func visible(_ id: String, _ checkpoint: String, inList: Bool = true) async throws {
            for _ in 0..<25 {
                if let rect = bounds(id, in: view), !rect.isEmpty,
                    view.bounds.insetBy(dx: -1, dy: -1).contains(rect)
                {
                    if !inList || bounds(nil, in: view)?.insetBy(dx: -1, dy: -1).contains(rect) == true {
                        observations[checkpoint] = true
                        try capture(checkpoint)
                        return
                    }
                }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            // Preserve any clipping observed on the older build. The runner
            // requires every checkpoint to be fully visible on the candidate.
            try capture(checkpoint)
            observations[checkpoint] = false
        }

        typealias Measurements = [String: [Double]]
        var main = Measurements()
        var process = Measurements()
        func measure(_ name: String, include: Bool, _ operation: (Int) -> Void) async throws {
            let count = 12
            let threadStart = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            let cpuStart = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
            for i in 0..<count {
                operation(i)
                try await settle()
            }
            let cpuEnd = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
            let threadEnd = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            if include {
                main[name, default: []].append(Double(threadEnd - threadStart) / 1_000_000 / Double(count))
                process[name, default: []].append(Double(cpuEnd - cpuStart) / 1_000_000 / Double(count))
            }
        }

        // A fresh query expands into the full catalog, then narrows to one row.
        let edits = [
            "e", "ex", "ext", "exte", "exten", "extend", "extende", "extended", "extended ",
            "extended 1", "extended 19", "extended 198",
        ]
        for batch in 0...5 {
            edit("")
            try await settle()
            try await measure("edit", include: batch > 0) { i in edit(edits[i]) }
            try await visible("source-demo.198", "edit-\(batch)", inList: false)
            guard bounds("filter-count", in: view) != nil, bounds("source-demo.abc", in: view) == nil,
                editor.stringValue == edits.last
            else { fail("Filter did not end on the single expected match") }
        }
        edit("extended keyboard")
        try await settle()
        try await visible("source-demo.1", "expand")
        for batch in 0...5 {
            try await measure("down", include: batch > 0) { _ in key("\u{F701}", kVK_DownArrow) }
            let expected = 1 + 12 * (batch + 1)
            try await visible("source-demo.\(expected)", "down-\(expected)")
            guard source.changes == 0, source.live == "demo.squirrel" else {
                fail("Browsing applied a source prematurely")
            }
        }
        key("\r", kVK_Return)
        try await settle()
        guard source.changes == 1, source.live == "demo.73", model.pinnedID == "demo.73", editor.stringValue == ""
        else {
            fail("Return did not select the 73rd row exactly once")
        }
        try await visible("source-demo.73", "confirm")
        let result: [String: Any] = [
            "mainCPUms": main, "processCPUms": process, "sourceCount": model.sources.count,
            "fullyVisible": observations,
            "editsPerBatch": 12, "warmupBatches": 1, "samplesPerActionType": 5, "settleTargetMs": 30,
            "windowWidth": size.width, "windowHeight": size.height, "confirmedRow": 73,
            "appliedChanges": source.changes,
        ]
        return try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
    }
}
