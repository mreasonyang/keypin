import AppKit
import Carbon
import Combine
import SwiftUI

@MainActor
final class AppController: NSObject, NSApplicationDelegate, NSWindowDelegate, NSPopoverDelegate {
    static let shared = AppController()

    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var panelWindow: NSWindow?
    private var lastWindowTopLeft: NSPoint?
    private var refreshScheduled = false
    private var renderedStatus: StatusItemContent?
    private let instanceLock = InstanceLock()
    var previewUpdates: UpdateViewModel?
    private lazy var updates = previewUpdates ?? UpdateViewModel(
        info: AppBuildInfo(bundle: Bundle.main), configuration: UpdateConfiguration(bundle: Bundle.main), isPreview: model.isPreview,
        makeDriver: { [weak self] configuration in
            SparkleUpdateDriver(configuration: configuration, allowsUpdates: { [weak self] in
                self?.model.showsOnboarding == false
            })
        }
    )
    private var editingMenu: NSMenu?
    private var editingMenuItem: NSMenuItem?
    private var editingCommands: [(item: NSMenuItem, key: String)] = []
    private var editingMenuLanguage: String?
    var launchMode: GUILaunchMode = .background
    var model = AppModel.shared
    var previewSettings = false
    var previewAbout = false
    var previewCompact = false
    var previewReduced = false
    var previewIncreasedContrast = false
    var previewLegacyAppearance = false
    var previewPopover = false
    var previewHeight: CGFloat?
    var previewQuery = ""
    var previewExpanded = false
    var previewInBackground = false

    private var maximumPanelHeight: CGFloat { previewHeight ?? 580 }
    private var initialPage: PanelPage { previewAbout ? .about : (previewSettings ? .settings : .main) }

    #if DEBUG
    var previewContentView: NSView? {
        guard model.isPreview else { return nil }
        return previewPopover ? popover?.contentViewController?.view : panelWindow?.contentView
    }

    var previewPresentation: NSPopover? { model.isPreview && previewPopover ? popover : nil }

    func closePreview() {
        guard model.isPreview, previewInBackground else { return }
        if previewPopover { popover?.performClose(nil) }
        else { panelWindow?.close() }
    }

    func reopenPreview() {
        guard model.isPreview, previewInBackground else { return }
        if previewPopover { togglePopover() } else { showWindow() }
    }
    #endif

    func applicationWillTerminate(_ notification: Notification) {
        guard !model.isPreview else { return }
        RuntimeDiagnostics.shared.finish()
        DiagnosticLogStore.shared.flush()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        guard adoptExistingInstance() == false else { return }
        if !model.isPreview, let executable = Bundle.main.executableURL {
            do { try Agent.migrateLoginItemAttribution(executable: executable) }
            catch { NSLog("Unable to update KeyPin login item attribution: %@", String(describing: error)) }
        }
        // Batch window checks don't need to insert an item into the user's menu bar.
        if !previewInBackground || previewPopover { configureStatusItem() }
        model.start()
        model.objectWillChange.sink { [weak self] _ in
            self?.scheduleStatusRefresh()
        }.store(in: &cancellables)
        let openWindowOnLaunch = model.isPreview ? true : LaunchPresentation.recordLaunch(
            mode: launchMode, requiresAttention: model.showsOnboarding || model.configError,
            build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        )
        // Lifetime belongs to the GUI, never the About view, CLI, or focus helper.
        // Keep the instance lock until process exit; Sparkle waits for termination
        // before installing/reopening, and LaunchAgent only restarts failed exits.
        model.$showsOnboarding.removeDuplicates().sink { [weak self] showing in
            self?.updates.startIfAllowed(onboardingComplete: !showing)
        }.store(in: &cancellables)
        updates.objectWillChange.sink { [weak self] _ in
            self?.scheduleStatusRefresh()
        }.store(in: &cancellables)
        NotificationCenter.default.publisher(for: NSLocale.currentLocaleDidChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.model.language == nil else { return }
                L10n.systemLanguageDidChange()
                self.renderedStatus = nil
                self.refreshEditingMenuTitles(force: true)
                self.model.objectWillChange.send()
                self.model.refresh()
            }
            .store(in: &cancellables)
        refreshStatusItem()
        if !model.isPreview { DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(openFromOutside),
            name: ConfigStore.openWindow,
            object: nil,
            suspensionBehavior: .deliverImmediately
        ) }
        if previewPopover {
            // Debug previews only: show the real menu-bar popover once the status item is placed.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.togglePopover() }
        } else if openWindowOnLaunch {
            // start() supplied a fresh catalog and requested login state this turn.
            showWindow(refresh: false)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return true
    }

    private func adoptExistingInstance() -> Bool {
        guard !model.isPreview else { return false }
        do {
            if try instanceLock.acquire(at: ConfigStore.directory.appendingPathComponent("gui.lock")) { return false }
            DistributedNotificationCenter.default().post(name: ConfigStore.openWindow, object: nil)
        } catch {
            let alert = NSAlert(error: error)
            alert.runModal()
        }
        NSApp.terminate(nil)
        return true
    }

    private func makePopover() -> NSPopover {
        preparePanelResources()
        // Reusing the AppKit container across presentations retained observation
        // records even after releasing the old hosting controller.
        let popover = NSPopover()
        popover.delegate = self
        let host = NSHostingController(rootView: Panel(model: model, updates: updates, page: initialPage,
                                                        maximumHeight: maximumPanelHeight, initialQuery: previewQuery,
                                                        initiallyExpanded: previewExpanded,
                                                        dismiss: { [weak popover] in popover?.performClose(nil) })
            .environment(\.previewReduceTransparency, previewReduced)
            .environment(\.previewIncreaseContrast, previewIncreasedContrast)
            .environment(\.previewLegacyAppearance, previewLegacyAppearance))
        // The panel measures itself; the popover follows its ideal height as pages change.
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host
        popover.behavior = .transient
        popover.animates = false
        // A status-item popover otherwise inherits the anchor's appearance,
        // which can differ from the isolated preview's requested light/dark mode.
        if model.isPreview { popover.appearance = NSApp.appearance }
        return popover
    }

    private func configureStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.imagePosition = .imageOnly
        item.button?.target = self
        item.button?.action = #selector(togglePopover)
        statusItem = item
        if !model.isPreview {
            DistributedNotificationCenter.default()
                .publisher(for: Notification.Name(kTISNotifyEnabledKeyboardInputSourcesChanged as String))
                .debounce(for: .milliseconds(50), scheduler: RunLoop.main)
                .sink { [weak self] _ in self?.model.refreshSourceArtwork() }
                .store(in: &cancellables)
        }
    }

    private var cancellables = Set<AnyCancellable>()

    /// A menu-bar launch doesn't need an editor, an app icon bitmap, or any SwiftUI views.
    private func preparePanelResources() {
        guard editingMenu == nil else { return }
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let icon = NSImage(contentsOf: url) {
            icon.size = NSSize(width: 128, height: 128)
            NSApp.applicationIconImage = icon
        }
        configureEditingMenu()
    }

    /// Published properties change one at a time. Present only their final
    /// values once the current main-thread transaction has completed.
    private func scheduleStatusRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshScheduled = false
            self.refreshStatusItem()
            self.refreshEditingMenuTitles()
        }
    }

    /// Accessory apps have no visible application menu, but AppKit still needs
    /// these key equivalents to send standard editing actions to the first responder.
    private func configureEditingMenu() {
        let menu = NSMenu()
        let edit = NSMenu()
        let editItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        editItem.submenu = edit
        menu.addItem(editItem)

        let commands: [(String, Selector, String, NSEvent.ModifierFlags)] = [
            ("menu.undo", Selector(("undo:")), "z", .command),
            ("menu.redo", Selector(("redo:")), "z", [.command, .shift]),
            ("menu.cut", #selector(NSText.cut(_:)), "x", .command),
            ("menu.copy", #selector(NSText.copy(_:)), "c", .command),
            ("menu.paste", #selector(NSText.paste(_:)), "v", .command),
            ("menu.select-all", #selector(NSText.selectAll(_:)), "a", .command)
        ]
        for (index, command) in commands.enumerated() {
            if index == 2 || index == 5 { edit.addItem(.separator()) }
            let (key, action, equivalent, modifiers) = command
            let item = NSMenuItem(title: "", action: action, keyEquivalent: equivalent)
            item.keyEquivalentModifierMask = modifiers
            // A nil target preserves native validation, text selection and undo routing.
            item.target = nil
            edit.addItem(item)
            editingCommands.append((item, key))
        }
        editingMenu = edit
        editingMenuItem = editItem
        refreshEditingMenuTitles(force: true)
        NSApp.mainMenu = menu
    }

    private func refreshEditingMenuTitles(force: Bool = false) {
        guard let editingMenu, force || editingMenuLanguage != model.language else { return }
        editingMenuLanguage = model.language
        let title = L10n.text("menu.edit")
        editingMenu.title = title
        editingMenuItem?.title = title
        for command in editingCommands { command.item.title = L10n.text(command.key) }
    }

    private func refreshStatusItem() {
        guard let button = statusItem?.button else { return }
        let content = StatusItemContent(model: model, update: updates.pendingUpdateVersion)
        guard renderedStatus != content else { return }
        if button.image !== model.currentSourceIcon { button.image = model.currentSourceIcon }
        button.appearsDisabled = content.state == .paused
        button.toolTip = content.toolTip
        button.setAccessibilityLabel(L10n.text("app.name"))
        button.setAccessibilityValue(button.toolTip)
        renderedStatus = content
    }

    @objc private func openFromOutside() {
        DispatchQueue.main.async { [weak self] in self?.showWindow() }
    }

    @objc private func togglePopover() {
        guard let button = statusItem?.button else { return }
        if let event = NSApp.currentEvent, event.type == .leftMouseUp,
           event.modifierFlags.intersection([.option, .command, .shift, .control]) == .option,
           model.toggleSavedChoice() { return }
        if let popover, popover.isShown {
            popover.performClose(nil)
            return
        }
        model.refreshSourceArtwork()
        if model.showsOnboarding { model.refreshLogin() }
        // A new menu-bar visit always starts at the picker, with no stale
        // search or settings page. The shared setup draft survives dismissal.
        let presentation = makePopover()
        popover = presentation
        // 附属应用的弹出层如果不成为关键窗口，开关会画成灰色，看起来像关着。
        if !previewInBackground { activateApplication() }
        presentation.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        guard presentation.isShown else { releasePopover(presentation); return }
        if !previewInBackground { presentation.contentViewController?.view.window?.makeKey() }
    }

    func showWindow(refresh: Bool = true) {
        if refresh {
            model.refreshSourceArtwork()
            model.refreshLogin()
        }
        if panelWindow == nil {
            preparePanelResources()
            let host = NSHostingController(rootView: Panel(model: model, updates: updates, inWindow: !previewCompact, page: initialPage,
                                                          maximumHeight: maximumPanelHeight, initialQuery: previewQuery,
                                                          initiallyExpanded: previewExpanded)
                .environment(\.previewReduceTransparency, previewReduced)
                .environment(\.previewIncreaseContrast, previewIncreasedContrast)
                .environment(\.previewLegacyAppearance, previewLegacyAppearance))
            // The shared header already reserves space for window controls. Don't add a second title-bar inset.
            if #available(macOS 13.3, *) { host.safeAreaRegions = [] }
            // Fit the window to the panel's ideal size and follow it when pages change.
            host.sizingOptions = [.minSize, .intrinsicContentSize, .maxSize]
            let window = NSWindow(contentViewController: host)
            window.delegate = self
            window.title = L10n.text("app.name")
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
            window.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
            window.standardWindowButton(.zoomButton)?.isHidden = true
            window.isMovableByWindowBackground = true
            window.isReleasedWhenClosed = false
            window.backgroundColor = .windowBackgroundColor
            window.isOpaque = false
            if let lastWindowTopLeft {
                window.setFrameTopLeftPoint(lastWindowTopLeft)
                window.setFrame(window.constrainFrameRect(window.frame, to: window.screen), display: false)
            } else {
                window.center()
            }
            panelWindow = window
        }
        if previewInBackground {
            // Batch snapshot/CI runs should leave the user's active window alone.
            panelWindow?.orderBack(nil)
            return
        }
        activateApplication()
        panelWindow?.makeKeyAndOrderFront(nil)
    }

    /// A closed panel must release its observation graph and search text.
    /// The shared model continues to own the setup draft and running services.
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === panelWindow else { return }
        lastWindowTopLeft = NSPoint(x: window.frame.minX, y: window.frame.maxY)
        panelWindow = nil
        window.delegate = nil
        if popover == nil { model.discardRowArtwork() }
    }

    func popoverDidClose(_ notification: Notification) {
        guard let closed = notification.object as? NSPopover else { return }
        releasePopover(closed)
    }

    private func releasePopover(_ closed: NSPopover) {
        guard closed === popover else { return }
        popover = nil
        closed.delegate = nil
        closed.contentViewController = nil
        if panelWindow == nil { model.discardRowArtwork() }
    }

    private func activateApplication() {
        if #available(macOS 14.0, *) { NSApp.activate() }
        else { NSApp.activate(ignoringOtherApps: true) }
    }

}

/// Login preferences, search, and setup drafts have no effect on menu-bar artwork.
struct StatusItemContent: Equatable {
    let state: RuntimeState
    let source: String
    private let image: ObjectIdentifier
    private let language: String?
    private let target: String?
    private let enabled: Bool
    private let quickToggle: Bool
    private let update: String?

    init(model: AppModel, update: String?) {
        state = model.runtimeState
        source = model.menuSourceName
        image = ObjectIdentifier(model.currentSourceIcon)
        language = model.language
        target = model.enabled && model.pinnedID == model.currentID ? nil : model.pinnedName
        enabled = model.enabled
        quickToggle = model.canQuickToggle
        self.update = update
    }

    var toolTip: String {
        let status = L10n.format("app.tooltip", L10n.text(state.localizationKey), source)
        let choice = target.map { L10n.format(enabled ? "ui.pin-name" : "ui.resume-source", $0) }
        let shortcut = quickToggle ? L10n.text(enabled ? "ui.quick-pause" : "ui.quick-resume") : nil
        let notice = update.map { L10n.format("about.update.reminder", $0) }
        return [status, choice, shortcut, notice].compactMap { $0 }.joined(separator: "\n")
    }
}
