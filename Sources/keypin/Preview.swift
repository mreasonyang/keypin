#if DEBUG
import AppKit
import Combine
import SwiftUI

/// A separate debug-only process with in-memory services; never starts Enforcer or Agent.
@MainActor
enum Preview {
    private static var launchObserver: NSObjectProtocol?
    @MainActor
    final class Store {
        var config: Config
        var choices: [InputChoice]
        var current: InputChoice
        var login = true
        var failed = false
        var saveFailed = false
        var saveFailuresRemaining = 0
        var loadFailed = false
        var loginFailed = false
        var secure = false
        var switching = false
        var conflictPaused = false
        var diagnosticMetadataEnabled = false
        var switchDelay: TimeInterval = 0
        var switchGeneration = 0
        var logRequests = 0
        var pendingChoices: [InputChoice]?
        var subscriptions = Set<AnyCancellable>()

        static let standardChoices = [InputChoice(id: "demo.abc", name: "ABC"),
                                      InputChoice(id: "demo.squirrel", name: "鼠须管 · 简体中文")]

        /// Exercise both native TIS artwork styles without looking at this
        /// Mac's catalog or shipping anyone's input-method assets.
        static func sampleIcon(_ id: String) -> NSImage? {
            if id == "demo.abc" { return NSImage(systemSymbolName: "globe", accessibilityDescription: nil) }
            guard id == "demo.squirrel" else { return nil }
            return NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
                NSColor.systemRed.setFill()
                NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: 18, height: 18), xRadius: 4, yRadius: 4).fill()
                let text = NSAttributedString(string: "中", attributes: [
                    .font: NSFont.systemFont(ofSize: 13, weight: .bold), .foregroundColor: NSColor.white
                ])
                let size = text.size()
                text.draw(at: NSPoint(x: (18 - size.width) / 2, y: (18 - size.height) / 2))
                return true
            }
        }

        init(state: String, language: String) {
            choices = Self.standardChoices
            current = choices[1]
            config = Config(sourceID: current.id, enabled: true, language: language, onboardingCompleted: true)
            if state.hasPrefix("first") {
                config = Config(sourceID: nil, enabled: false, language: language)
                login = false
            }
            if state == "first-save-error" || state == "save-failure" { saveFailed = true }
            if state == "first-save-retry" || state == "save-retry" { saveFailuresRemaining = 1 }
            if state == "config-error" || state == "settings-config-error" { loadFailed = true }
            if state == "settings-login-error" { loginFailed = true }
            if state == "first-login-error" { loginFailed = true; failed = true }
            if state == "paused" || state == "paused-long-name" { config.enabled = false; current = choices[0] }
            if state == "skipped" { config.sourceID = nil; config.enabled = false }
            if state == "single" {
                choices = [current]
            }
            if state == "paused-missing" { config.sourceID = "missing"; config.enabled = false }
            if state == "duplicates" {
                choices.append(InputChoice(id: "demo.other.abc", name: choices[0].name))
            }
            if state == "missing" { config.sourceID = "missing" }
            if state == "empty" || state == "first-empty" || state == "first-refresh" {
                choices = []
                config = Config(sourceID: nil, enabled: false, language: language, onboardingCompleted: state == "empty")
            }
            if state == "failure" { failed = true; config.enabled = false }
            if state == "secure" { secure = true; current = choices[0] }
            if state == "switching" { switching = true; current = choices[0] }
            if state == "conflict" { conflictPaused = true; current = choices[0] }
            if state == "delayed-switch" { switchDelay = 15 }
            if state == "waiting" || state == "error" || state == "retry-success" { current = choices[0] }
            if ["many", "first-many", "long-error", "many-200", "many-last"].contains(state) {
                let count = state == "many-200" || state == "many-last" ? 198 : 12
                choices += (1...count).map { InputChoice(id: "demo.\($0)", name: "\($0) · Extended Keyboard Input Source — Long Name") }
                if state == "many-last" {
                    current = choices[count + 1]
                    config.sourceID = current.id
                }
            }
            if ["long-name", "first-long-name", "first-long-confirm", "paused-long-name"].contains(state) {
                choices[1] = InputChoice(id: choices[1].id,
                                        name: String(repeating: "Extended multilingual input source — 简体中文 · 日本語 · 한국어 · ", count: 4))
                if state != "paused-long-name" { current = choices[1] }
            }
        }

        func readChoices() -> [InputChoice] {
            if let pendingChoices {
                choices = pendingChoices
                self.pendingChoices = nil
            }
            return choices
        }

        func apply(completion: @escaping (SwitchOutcome) -> Void) {
            conflictPaused = false
            if secure { completion(.secureInput); return }
            if failed { completion(.failed("Preview: input source did not change")); return }
            guard let choice = choices.first(where: { $0.id == config.sourceID }) else {
                completion(.missingSource)
                return
            }
            guard switchDelay > 0 else {
                current = choice
                completion(.success)
                return
            }
            switchGeneration += 1
            let generation = switchGeneration
            switching = true
            DispatchQueue.main.asyncAfter(deadline: .now() + switchDelay) { [weak self] in
                guard let self, self.switchGeneration == generation else { return }
                self.switching = false
                self.current = choice
                completion(.success)
            }
        }

        func cancelSwitch() {
            switchGeneration += 1
            switching = false
        }
    }

    static func configure(arguments: [String]) {
        let state = arguments.count > 1 ? arguments[1] : "active"
        let language = arguments.count > 2 ? arguments[2] : "zh-Hans"
        let appearance = arguments.count > 3 ? arguments[3] : "light"
        let store = Store(state: state, language: language)
        // A failed configuration load cannot supply a language; keep the requested
        // fixture locale explicit without touching preferences or live files.
        L10n.languageCode = L10n.normalized(language)
        let services = AppServices(
            load: {
                if store.loadFailed { throw NSError(domain: "Preview.Load", code: 1) }
                return store.config
            }, save: {
                if store.saveFailed || store.saveFailuresRemaining > 0 {
                    store.saveFailuresRemaining = max(0, store.saveFailuresRemaining - 1)
                    throw NSError(domain: "Preview.Save", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: "Preview: configuration could not be saved."])
                }
                store.config = $0
            }, choices: { store.readChoices() }, current: { store.current },
            loginEnabled: { store.login }, setLogin: {
                if store.loginFailed { throw AgentError("Preview: login registration failed") }
                store.login = $0
            },
            apply: { store.apply(completion: $0) },
            secureInput: { store.secure },
            isSwitching: { store.switching },
            cancelSwitch: { store.cancelSwitch() },
            // Optional bundle-only visual fixtures; never read the live input-source catalog.
            sourceIcon: { id in
                if state == "artwork" || state == "first-artwork" { return Store.sampleIcon(id) }
                guard let url = Bundle.main.url(forResource: id, withExtension: "tiff", subdirectory: "PreviewArtwork") else { return nil }
                return NSImage(contentsOf: url)
            },
            isConflictPaused: { store.conflictPaused },
            diagnosticMetadataEnabled: { store.diagnosticMetadataEnabled },
            setDiagnosticMetadataEnabled: { store.diagnosticMetadataEnabled = $0 },
            openLogFolder: { finish in
                // Simulate the reply without touching the user's logs or Finder.
                store.logRequests += 1
                let success = state != "settings-logs" || store.logRequests > 1
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { finish(success) }
            }
        )
        let controller = AppController.shared
        controller.model = AppModel(services: services, isPreview: true)
        if state == "error" || state == "retry-success" {
            controller.model.receiveAutomaticOutcome(.failed("Preview: input source did not change"))
        }
        if state == "long-error" {
            controller.model.receiveAutomaticOutcome(.failed(String(repeating: "Preview: input source did not change. ", count: 20)))
        }
        controller.previewSettings = state.hasPrefix("settings")
        if state == "settings-busy" || state == "settings-busy-completes" { controller.model.loginBusy = true }
        controller.previewAbout = state.hasPrefix("about")
        if state.hasPrefix("about-update") {
            controller.previewUpdates = updateFixture(state: state)
        }
        controller.previewCompact = arguments.contains("compact")
        controller.previewReduced = appearance == "reduced"
        controller.previewIncreasedContrast = arguments.contains("contrast")
        controller.previewLegacyAppearance = arguments.contains("legacy")
        controller.previewPopover = arguments.contains("popover")
        controller.previewHeight = arguments.contains("short") ? 420 : nil
        controller.previewExpanded = arguments.contains("--expanded")
        if let query = arguments.first(where: { $0.hasPrefix("--query=") }) {
            controller.previewQuery = String(query.dropFirst("--query=".count))
        }
        configureTransitions(state: state, store: store, model: controller.model)
        controller.launchMode = .explicitWindow
        let dark = appearance == "dark"
        let name: NSAppearance.Name = controller.previewIncreasedContrast
            ? (dark ? .accessibilityHighContrastDarkAqua : .accessibilityHighContrastAqua)
            : (dark ? .darkAqua : .aqua)
        NSApplication.shared.appearance = NSAppearance(named: name)
        let snapshot = arguments.first { $0.hasPrefix("--snapshot=") }.map { String($0.dropFirst("--snapshot=".count)) }
        // A single snapshot captures key-window colors. Batch smoke tests
        // stay in the background even when they also write snapshots.
        controller.previewInBackground = arguments.contains("--smoke-test") || arguments.contains("--walkthrough")
        let renderOnce = controller.previewInBackground || snapshot != nil
        let startsOnConfirmation = ["first-confirm", "first-long-confirm", "first-artwork"].contains(state)
        if startsOnConfirmation || state == "first-refresh" || renderOnce {
            // Exercise real window creation and layout on CI's older macOS runtime.
            // This entry point only exists in debug builds with in-memory services.
            // Opening a popover performs one more catalog read after app launch.
            // Arm refresh fixtures and drive controls only after that read.
            let presented = controller.previewPopover ? NSPopover.didShowNotification : NSApplication.didFinishLaunchingNotification
            launchObserver = NotificationCenter.default.addObserver(
                forName: presented, object: nil, queue: .main
            ) { _ in
                DispatchQueue.main.async {
                    if let launchObserver { NotificationCenter.default.removeObserver(launchObserver) }
                    launchObserver = nil
                    if state == "first-refresh" { store.pendingChoices = Store.standardChoices }
                    if startsOnConfirmation { controller.model.confirmSetupChoice("demo.squirrel") }
                    guard renderOnce else { return }
                    let walkthrough = arguments.contains("--walkthrough")
                    let audit = arguments.contains("--accessibility") || walkthrough
                    if audit { PreviewAccessibility.prepare() }
                    if walkthrough {
                        Task { @MainActor in
                            do {
                                try await PreviewWalkthrough(controller: controller, store: store).run(state)
                                print("PASS: preview controls \(state)")
                                exit(0)
                            } catch {
                                fputs("Preview controls \(state): \(error)\n", stderr)
                                exit(8)
                            }
                        }
                        return
                    }
                    if arguments.contains("--exercise") {
                        exercise(state: state, model: controller.model, recover: arguments.contains("--recover"))
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                        guard let view = controller.previewContentView, view.window?.isVisible == true,
                              view.bounds.width >= 300, view.bounds.height >= 100,
                              view.bounds.height <= (controller.previewHeight ?? 580) + 1 else { exit(1) }
                        view.layoutSubtreeIfNeeded()
                        if audit { PreviewAccessibility.report(view) }
                        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { exit(2) }
                        view.cacheDisplay(in: view.bounds, to: bitmap)
                        // A valid ideal size alone cannot catch headers and footers
                        // laid out beyond the hosting view's visible rectangle.
                        if !controller.previewSettings && !controller.previewAbout {
                            guard hasControlsAtBothEdges(bitmap, height: view.bounds.height) else {
                                fputs("Missing header or footer in preview\n", stderr)
                                exit(5)
                            }
                        }
                        if let snapshot {
                            // Compact layouts rely on a backdrop outside the view.
                            // Use the native window color, never desktop contents.
                            if controller.previewPopover || controller.previewCompact,
                               let context = NSGraphicsContext(bitmapImageRep: bitmap) {
                                NSGraphicsContext.saveGraphicsState()
                                NSGraphicsContext.current = context
                                view.effectiveAppearance.performAsCurrentDrawingAppearance {
                                    NSColor.windowBackgroundColor.setFill()
                                    NSRect(origin: .zero, size: bitmap.size).fill(using: .destinationOver)
                                }
                                NSGraphicsContext.restoreGraphicsState()
                            }
                            guard let png = bitmap.representation(using: .png, properties: [:]) else { exit(3) }
                            do { try png.write(to: URL(fileURLWithPath: snapshot)) }
                            catch { fputs("Could not write preview: \(error)\n", stderr); exit(4) }
                            print("\(state) \(language) \(appearance) \(view.bounds.size)")
                        }
                        print("PASS: preview window rendered")
                        exit(0)
                    }
                }
            }
        }
    }

    /// Reach post-action screenshots through the normal model and in-memory
    /// services. These checks exercise state transitions, not keyboard delivery.
    private static func exercise(state: String, model: AppModel, recover: Bool) {
        func check(_ condition: Bool, line: UInt = #line) {
            guard condition else { fputs("Unexpected state in \(state) at line \(line)\n", stderr); exit(6) }
        }
        switch state {
        case "first-refresh":
            check(model.sources.isEmpty)
            model.refreshSourceArtwork()
            check(model.sources == Store.standardChoices && model.showsOnboarding)
        case "first-source-gone":
            model.confirmSetupChoice("demo.squirrel")
            DispatchQueue.main.async {
                check(model.setupStep == 1 && !model.canFinishSetup)
                model.finishSetup()
                check(model.showsOnboarding && model.isInitialSetup)
                if recover {
                    model.setupStep = 0
                    model.refreshSourceArtwork()
                    model.confirmSetupChoice("demo.squirrel")
                    check(model.setupStep == 1 && model.canFinishSetup)
                }
            }
        case "first-save-retry", "first-login-error":
            model.confirmSetupChoice("demo.abc")
            model.setupLoginRequested = true
            model.finishSetup()
            if state == "first-login-error" {
                check(!model.showsOnboarding && !model.loginEnabled && model.notices.map(\.id) == [.input, .login])
            } else {
                check(model.showsOnboarding && model.setupStep == 1 && model.notices.map(\.id) == [.save])
                check(!model.loginEnabled && model.currentID == "demo.squirrel")
                if recover {
                    model.finishSetup()
                    check(!model.showsOnboarding && model.loginEnabled && model.currentID == "demo.abc")
                    check(model.runtimeState == .keeping && model.notices.isEmpty)
                }
            }
        case "settings-login-error":
            model.setLogin(false)
            check(model.loginEnabled && model.notices.map(\.id) == [.login])
        case "settings-logs":
            model.openDiagnosticLogs()
            check(model.logFolder == .opening)
        case "retry-success":
            check(model.canRetrySwitch)
            model.retry()
            check(model.runtimeState == .keeping && model.notices.isEmpty)
        case "delayed-switch":
            check(model.choose("demo.abc") && model.runtimeState == .switching)
            model.pauseKeeping()
            check(model.runtimeState == .paused && model.currentID == "demo.squirrel" && !model.switching)
        default: check(false)
        }
    }

    /// Check for contrast in the first and last 34 pt, without committing
    /// pixel snapshots or assuming a particular system font, accent or scale.
    private static func hasControlsAtBothEdges(_ image: NSBitmapImageRep, height: CGFloat) -> Bool {
        let band = Int(34 * CGFloat(image.pixelsHigh) / height)
        return [0, image.pixelsHigh - band].allSatisfy { start in
            var low: CGFloat = 1
            var high: CGFloat = 0
            for y in stride(from: start, to: start + band, by: 2) {
                for x in stride(from: 4, to: image.pixelsWide - 4, by: 3) {
                    guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                    let gray = (color.redComponent + color.greenComponent + color.blueComponent) / 3
                    // In a popover the background is supplied by AppKit outside the host view.
                    let value = gray * color.alphaComponent + (1 - color.alphaComponent) * 0.5
                    low = min(low, value)
                    high = max(high, value)
                    if high - low > 0.15 { return true }
                }
            }
            return false
        }
    }

    /// Only the debug preview can inject this in-memory driver. No Sparkle object,
    /// defaults domain, network request, or installed application is involved.
    private static func updateFixture(state: String) -> UpdateViewModel {
        let configuration = UpdateConfiguration(feed: UpdateConfiguration.releaseFeed,
            publicKey: "11qYAYKxCrfVS/7TyWQHOg7hcvPapiMlrwIaaPcHURo=",
            bundleIdentifier: "app.keypin", isApplicationBundle: true)!
        let driver = UpdatePreviewDriver()
        driver.failsToStart = state == "about-update-failure"
        driver.pendingUpdateVersion = state == "about-update-available" ? driver.availableVersion : nil
        let model = UpdateViewModel(info: AppBuildInfo(bundle: L10n.appBundle), configuration: configuration,
                                    makeDriver: { _ in driver })
        model.startIfAllowed(onboardingComplete: true)
        return model
    }

    private final class UpdatePreviewDriver: UpdateDriving {
        // Always illustrate an upgrade, even after the real app version changes.
        let availableVersion: String = {
            let current = AppBuildInfo(bundle: L10n.appBundle).version ?? "0.0.0"
            var components = current.components(separatedBy: ".")
            let patch = components.popLast().flatMap(Int.init) ?? 0
            return (components + [String(patch + 1)]).joined(separator: ".")
        }()
        var failsToStart = false
        var canCheckForUpdates = true
        var automaticallyChecksForUpdates = false { didSet { onChange?() } }
        var automaticallyDownloadsUpdates = false { didSet { onChange?() } }
        var pendingUpdateVersion: String?
        var onChange: (() -> Void)?
        func start() throws { if failsToStart { throw URLError(.unknown) } }
        func checkForUpdates() {
            // Clicking Check discovers the fixture; Review dismisses its reminder.
            pendingUpdateVersion = pendingUpdateVersion == nil ? availableVersion : nil
            onChange?()
        }
    }

    private static func configureTransitions(state: String, store: Store, model: AppModel) {
        if state == "first-source-gone" {
            model.$setupStep.filter { $0 == 1 }.first()
                .sink { [weak store, weak model] _ in
                    // @Published emits before assignment; queue the catalog
                    // change so the confirmation screen observes step 1.
                    DispatchQueue.main.async {
                        guard let store, let model else { return }
                        let available = store.choices
                        store.choices.removeAll { $0.id == model.setupSourceID }
                        model.refresh()
                        // Keep the source absent during a second validation on
                        // the confirmation page. Back → Refresh restores it.
                        model.$setupStep.filter { $0 == 0 }.first()
                            .sink { [weak store] _ in store?.pendingChoices = available }
                            .store(in: &store.subscriptions)
                    }
                }
                .store(in: &store.subscriptions)
        }
        if state == "settings-busy-completes" {
            // This exercises the UI transition only. Preview login services are
            // intentionally synchronous, so never block them to imitate Agent.
            NotificationCenter.default.publisher(for: NSApplication.didFinishLaunchingNotification)
                .first()
                .receive(on: RunLoop.main)
                .sink { [weak store, weak model] _ in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
                        guard let store, let model else { return }
                        store.login = false
                        model.loginBusy = false
                        model.refreshLogin()
                    }
                }
                .store(in: &store.subscriptions)
        }
    }
}
#endif
