import AppKit
import Carbon
import Foundation

/// Services are injected so previews and tests cannot switch the user's keyboard or edit login items.
struct AppServices {
    var load: () throws -> Config
    var save: (Config) throws -> Void
    var choices: () -> [InputChoice]
    var current: () -> InputChoice
    var loginEnabled: () -> Bool
    var setLogin: (Bool) throws -> Void
    var apply: (@escaping (SwitchOutcome) -> Void) -> Void
    var updateConfig: (((inout Config) -> Void) throws -> Config)? = nil
    var secureInput: () -> Bool = { false }
    var isSwitching: () -> Bool = { false }
    var cancelSwitch: () -> Void = {}
    var sourceIcon: (String) -> NSImage? = { _ in nil }
    var isConflictPaused: () -> Bool = { false }
    var recordDiagnostics: (DiagnosticSnapshot) -> Void = { _ in }
    var diagnosticMetadataEnabled: () -> Bool = { false }
    var setDiagnosticMetadataEnabled: (Bool) -> Void = { _ in }
    var uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var sourceAvailable: ((String) -> Bool)? = nil
    var openLogFolder: (@escaping (Bool) -> Void) -> Void = { $0(false) }

    static var live: AppServices {
        AppServices(
            load: { try ConfigStore.loadChecked() }, save: { try ConfigStore.save($0) },
            choices: { Catalog.choices() },
            current: Catalog.current,
            loginEnabled: { Agent.isLoginEnabled },
            setLogin: { on in
                if on {
                    guard let executable = Bundle.main.executableURL else { throw AgentError(L10n.text("warn.no-executable")) }
                    try Agent.install(executable: executable, installCLICommand: false)
                } else { try Agent.uninstall(stopRunningAgent: false) }
            },
            apply: { completion in Enforcer.shared.enforce(force: true, finish: completion) },
            // Keep the main thread responsive if a separate CLI writer stalls.
            updateConfig: { edit in try ConfigStore.update(wait: .milliseconds(32), edit) },
            secureInput: { IsSecureEventInputEnabled() },
            isSwitching: { Enforcer.shared.isSwitching },
            cancelSwitch: { Enforcer.shared.cancelForPause() },
            sourceIcon: { Catalog.icon(for: $0) },
            isConflictPaused: { Enforcer.shared.isConflictPaused },
            recordDiagnostics: { RuntimeDiagnostics.shared.observe($0) },
            diagnosticMetadataEnabled: { DiagnosticPreferences.includeApplicationMetadata },
            setDiagnosticMetadataEnabled: { enabled in
                UserDefaults.standard.set(enabled, forKey: DiagnosticPreferences.metadataKey)
                if !enabled {
                    DiagnosticLogStore.shared.maintain(removingApplicationMetadata: true) { success in
                        guard !success else { return }
                        DispatchQueue.main.async {
                            let alert = NSAlert()
                            alert.messageText = L10n.text("warn.diagnostic-cleanup")
                            alert.runModal()
                        }
                    }
                }
            },
            sourceAvailable: { Catalog.find($0) != nil },
            openLogFolder: { completion in
                DiagnosticLogStore.shared.prepareDirectory { result in
                    guard case .success(let folder) = result else { completion(false); return }
                    completion(NSWorkspace.shared.open(folder))
                }
            }
        )
    }
}

/// Keep independent failures separate so the panel offers the right recovery action.
struct PanelNotice: Identifiable, Equatable {
    enum Kind { case configuration, save, input, secureInput, login }
    let id: Kind
    let message: String
}

enum LogFolderState { case idle, opening, failed }

final class AppModel: ObservableObject {
    static let shared = AppModel()
    @Published var sources: [InputChoice] = [] {
        didSet {
            // Build lookup data once per catalog change. A short list of
            // matches must still disambiguate names from the full catalog.
            sourcesByID = Dictionary(sources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var names: Set<String> = []
            duplicateSourceNames.removeAll()
            for choice in sources where !names.insert(choice.name).inserted { duplicateSourceNames.insert(choice.name) }
            sourceArtwork.removeAll()
        }
    }
    private var sourcesByID: [String: InputChoice] = [:]
    private var nextCatalogCheck: TimeInterval = 0
    private(set) var duplicateSourceNames: Set<String> = []
    @Published var currentName = ""
    @Published var currentID = ""
    @Published private(set) var currentSourceIcon: NSImage = MenuBarIcon.image
    @Published var pinnedID: String?
    @Published var enabled = false
    @Published var loginEnabled = false
    @Published var loginBusy = false
    @Published var switching = false
    @Published var language: String?
    @Published private(set) var notices: [PanelNotice] = []
    var warning: String? { notices.isEmpty ? nil : notices.map(\.message).joined(separator: "\n") }
    @Published private(set) var diagnosticMetadataEnabled = false
    @Published private(set) var logFolder: LogFolderState = .idle
    @Published private(set) var secureInput = false
    @Published private(set) var automaticSwitching = false
    @Published private(set) var conflictPaused = false
    @Published private(set) var configError = false
    @Published private(set) var showsOnboarding = false
    @Published var setupStep = 0
    @Published var setupSourceID: String?
    @Published var setupKeepEnabled = true
    // nil means leave the current login setting unchanged, including while its read is pending.
    @Published var setupLoginRequested: Bool?
    private var needsOnboarding = false
    private let services: AppServices
    private struct SwitchWarning {
        let outcome: SwitchOutcome

        var notice: PanelNotice? {
            message.map { PanelNotice(id: outcome == .secureInput ? .secureInput : .input, message: $0) }
        }

        var message: String? {
            switch outcome {
            case .success: return nil
            case .secureInput: return L10n.text("enf.secure")
            case .missingSource: return L10n.text("warn.missing")
            case .failed(let message): return L10n.format("warn.switch", message)
            case .busy: return L10n.text("warn.busy")
            }
        }
    }
    private var saveErrorDetail: String?
    private var manualWarning: SwitchWarning?
    private var automaticWarning: SwitchWarning?
    private var loginErrorDetail: String?
    private var request = 0
    private var loginRefresh = 0
    private var checkingLogin = false
    // Cache the normalized artwork, including the fallback, so menus and list
    // rows share one image without querying the catalog during every redraw.
    private var sourceArtwork: [String: NSImage] = [:]
    let isPreview: Bool

    init(services: AppServices = .live, isPreview: Bool = false) {
        self.services = services
        self.isPreview = isPreview
    }

    func sourceLabel(_ choice: InputChoice) -> String {
        duplicateSourceNames.contains(choice.name) ? "\(choice.name) · \(choice.id)" : choice.name
    }

    private var pinnedChoice: InputChoice? { pinnedID.flatMap { sourcesByID[$0] } }
    var pinnedName: String? { pinnedChoice.map(sourceLabel) }
    var targetMissing: Bool { pinnedID != nil && pinnedChoice == nil }
    var canEnable: Bool { pinnedChoice != nil && !configError }
    /// After skipping setup, the switch can pin the current source. A removed
    /// saved source must never silently fall back to a different keyboard.
    var resumeChoice: InputChoice? {
        let id = pinnedID ?? currentID
        guard !configError, !id.isEmpty else { return nil }
        return sourcesByID[id]
    }
    var canToggleKeeping: Bool { !configError && (enabled || resumeChoice != nil) }
    var canQuickToggle: Bool {
        !showsOnboarding && !needsOnboarding && pinnedID != nil && resumeChoice != nil
    }

    /// A menu-bar shortcut must not make an initial choice or hide a failed write.
    func toggleSavedChoice() -> Bool {
        refresh()
        guard canQuickToggle else { return false }
        let requested = !enabled
        setKeeping(requested)
        return enabled == requested && !configError && notices.isEmpty
    }

    func setKeeping(_ on: Bool) {
        guard on != enabled, canToggleKeeping else { return }
        if on {
            if let choice = resumeChoice { choose(choice.id) }
        } else {
            pauseKeeping()
        }
    }
    var canRetrySwitch: Bool {
        !configError && !targetMissing && !switching && !automaticSwitching && !secureInput
            && (manualWarning != nil || (enabled && (automaticWarning != nil || conflictPaused)))
    }
    var runtimeState: RuntimeState {
        RuntimeState.resolve(config: Config(sourceID: pinnedID, enabled: enabled),
                             currentID: currentID, targetAvailable: pinnedChoice != nil,
                             secureInput: secureInput, switching: switching || (enabled && automaticSwitching),
                             failed: manualWarning != nil || (enabled && automaticWarning != nil),
                             configurationError: configError, conflictPaused: conflictPaused)
    }
    var menuSourceName: String {
        currentName.isEmpty ? L10n.text("ui.follow-system") : sourceLabel(InputChoice(id: currentID, name: currentName))
    }

    var statusKey: String { runtimeState.localizationKey }

    func sourceIcon(for id: String) -> NSImage {
        guard !id.isEmpty, id == currentID || sourcesByID[id] != nil else { return MenuBarIcon.image }
        if let image = sourceArtwork[id] { return image }
        let image = MenuBarIcon.inputSourceImage(services.sourceIcon(id))
        sourceArtwork[id] = image
        return image
    }

    func refreshSourceArtwork() {
        // Row artwork can change even when the current source keeps using the
        // same fallback image, so explicitly invalidate the observable view.
        objectWillChange.send()
        sourceArtwork.removeAll()
        refresh()
    }

    /// The menu bar needs exactly one image when both presentations are
    /// closed. Drop decoded artwork for any rows visited while scrolling.
    func discardRowArtwork() {
        guard sourceArtwork.count > 1 || sourceArtwork[currentID] == nil else { return }
        let displayed = sourceArtwork[currentID]
        sourceArtwork.removeAll(keepingCapacity: false)
        sourceArtwork[currentID] = displayed
    }

    func start() {
        if isPreview { refresh() }
        else {
            connect(to: Enforcer.shared)
            Enforcer.shared.start()
            Enforcer.shared.kick(reloadCatalog: true)
        }
        if needsOnboarding && !configError { prepareSetup() }
        else { refreshLogin() }
    }

    /// The UI and background check sample the same configuration, current
    /// source and secure-input state. Mutations still revalidate immediately.
    func connect(to enforcer: Enforcer) {
        enforcer.onPoll = { [weak self] reloadCatalog in self?.refresh(reloadCatalog: reloadCatalog) }
        enforcer.onUpdate = { [weak self] in _ = self?.refresh(reloadCatalog: false) }
        enforcer.onAutomaticOutcome = { [weak self] outcome in
            guard let self else { return }
            // A failed lookup can precede the catalog notification.
            if outcome == .missingSource && !self.targetMissing { self.refresh() }
            self.applyAutomaticOutcome(outcome)
        }
    }

    /// Explicit refreshes and validation of a user selection always read the latest catalog.
    func refresh() {
        _ = refresh(reloadCatalog: true)
    }

    private func refresh(reloadCatalog: Bool) -> EnforcementObservation {
        let metadataEnabled = services.diagnosticMetadataEnabled()
        if diagnosticMetadataEnabled != metadataEnabled { diagnosticMetadataEnabled = metadataEnabled }
        let previousTarget = pinnedID
        let wasEnabled = enabled
        let previousCurrent = currentID
        do {
            let config = try services.load()
            needsOnboarding = config.needsOnboarding
            let code = L10n.normalized(config.language)
            if L10n.languageCode != code { L10n.languageCode = code }
            if language != code { language = code }
            if pinnedID != config.sourceID { pinnedID = config.sourceID }
            if enabled != config.enabled { enabled = config.enabled }
            if configError { configError = false }
        } catch {
            if !configError { configError = true }
            if enabled { enabled = false }
        }
        if previousTarget != pinnedID || wasEnabled != enabled || configError {
            // An external pause or target change also invalidates late manual callbacks.
            request += 1
            if switching { switching = false }
            manualWarning = nil
            automaticWarning = nil
        }
        if wasEnabled && !enabled { services.cancelSwitch() }
        let current = services.current()
        let now = services.uptime()
        // Catalog notifications and opening either panel call refreshSourceArtwork.
        // Also refresh at wake, on a new target/current source, and periodically
        // in case macOS missed a notification. Missing targets keep fast recovery.
        if reloadCatalog || current.id != currentID || current.name != currentName || previousTarget != pinnedID
            || now >= nextCatalogCheck || (enabled && (!wasEnabled || sources.isEmpty || missingSourceMayHaveReturned)) {
            let choices = services.choices()
            nextCatalogCheck = now + 60
            if sources != choices { sources = choices }
        }
        if currentName != current.name { currentName = current.name }
        if currentID != current.id {
            if sourcesByID[currentID] == nil { sourceArtwork.removeValue(forKey: currentID) }
            currentID = current.id
        }
        let icon = sourceIcon(for: current.id)
        if currentSourceIcon !== icon { currentSourceIcon = icon }
        let secure = services.secureInput()
        if secureInput != secure { secureInput = secure }
        let activeSwitch = services.isSwitching()
        if automaticSwitching != activeSwitch { automaticSwitching = activeSwitch }
        let pausedForConflict = enabled && services.isConflictPaused()
        if conflictPaused != pausedForConflict { conflictPaused = pausedForConflict }
        if previousCurrent != current.id && current.id == pinnedID {
            clearSwitchWarnings()
        }
        // The system may leave secure input without performing a source switch.
        if !secure {
            if manualWarning?.outcome == .secureInput { manualWarning = nil }
            if automaticWarning?.outcome == .secureInput { automaticWarning = nil }
        }
        updateNoticesAndDiagnostics()
        return EnforcementObservation(config: Config(sourceID: pinnedID, enabled: enabled),
                                      currentID: current.id, secureInput: secure, targetMissing: targetMissing)
    }

    // Probe just the saved identifier instead of enumerating every keyboard
    // on each tick while a user has an uninstalled input method pinned.
    private var missingSourceMayHaveReturned: Bool {
        guard targetMissing, let pinnedID else { return false }
        return services.sourceAvailable?(pinnedID) ?? true
    }

    private func updateNoticesAndDiagnostics() {
        var messages: [PanelNotice] = []
        if configError { messages.append(PanelNotice(id: .configuration, message: L10n.text("warn.config"))) }
        else {
            let inputNotice: PanelNotice?
            if enabled && targetMissing { inputNotice = PanelNotice(id: .input, message: L10n.text("warn.missing")) }
            else if let manualWarning { inputNotice = manualWarning.notice }
            else if conflictPaused { inputNotice = PanelNotice(id: .input, message: L10n.text("warn.conflict")) }
            else { inputNotice = enabled ? automaticWarning?.notice : nil }
            // Keep the error detail, not a translated sentence, so changing the app
            // language also updates warnings that remain visible until recovery.
            if let saveErrorDetail { messages.append(PanelNotice(id: .save, message: L10n.format("warn.save", saveErrorDetail))) }
            if let inputNotice { messages.append(inputNotice) }
            if let loginErrorDetail { messages.append(PanelNotice(id: .login, message: L10n.format("warn.login", loginErrorDetail))) }
        }
        if notices != messages { notices = messages }
        services.recordDiagnostics(DiagnosticSnapshot(state: runtimeState, secureInput: secureInput,
            keepingEnabled: enabled, targetAvailable: pinnedChoice != nil,
            currentMatchesTarget: currentID == pinnedID, configurationError: configError))
    }

    func receiveAutomaticOutcome(_ outcome: SwitchOutcome) {
        refresh()
        applyAutomaticOutcome(outcome)
    }

    // The enforcer has already delivered the latest observation before this
    // callback. Only republish notices if the warning state actually changed.
    private func applyAutomaticOutcome(_ outcome: SwitchOutcome) {
        guard enabled, let target = pinnedID, !configError else { return }
        switch outcome {
        case .success:
            guard currentID == target, manualWarning != nil || automaticWarning != nil else { return }
            clearSwitchWarnings()
        case .busy: return
        case .secureInput where !secureInput: return
        case .missingSource where targetMissing: return
        default:
            guard automaticWarning?.outcome != outcome else { return }
            automaticWarning = SwitchWarning(outcome: outcome)
        }
        updateNoticesAndDiagnostics()
    }

    private func clearSwitchWarnings() {
        manualWarning = nil
        automaticWarning = nil
    }

    func refreshLogin() {
        guard !loginBusy, !checkingLogin else { return }
        if isPreview {
            let enabled = services.loginEnabled()
            if loginEnabled != enabled { loginEnabled = enabled }
            return
        }
        checkingLogin = true
        loginRefresh += 1
        let token = loginRefresh
        let check = services.loginEnabled
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let enabled = check()
            DispatchQueue.main.async {
                guard let self else { return }
                self.checkingLogin = false
                guard !self.loginBusy, token == self.loginRefresh else { return }
                if self.loginEnabled != enabled { self.loginEnabled = enabled }
            }
        }
    }

    @discardableResult
    private func update(_ edit: (inout Config) -> Void) -> Bool {
        do {
            if let transaction = services.updateConfig { _ = try transaction(edit) }
            else {
                var config = try services.load()
                edit(&config)
                try services.save(config)
            }
            saveErrorDetail = nil
            _ = refresh(reloadCatalog: false)
            return true
        } catch {
            saveErrorDetail = error.localizedDescription
            _ = refresh(reloadCatalog: false)
            return false
        }
    }

    @discardableResult
    func choose(_ id: String) -> Bool {
        // The source can be removed while the panel is open, before the next notification.
        // Validate against the current catalog before committing a new target.
        refresh()
        guard !id.isEmpty, sourcesByID[id] != nil, !configError else { return false }
        // A real source selection always means keep this source. Publish both values
        // together so enforcement never observes a new target with the old mode.
        guard update({ $0.sourceID = id; $0.enabled = true }) else { return false }
        apply()
        return true
    }

    func pauseKeeping() {
        let wasEnabled = enabled
        guard update({ $0.enabled = false }) else { return }
        request += 1
        if switching { switching = false }
        clearSwitchWarnings()
        if !wasEnabled { services.cancelSwitch() }
        updateNoticesAndDiagnostics()
    }

    func retry() {
        guard canRetrySwitch else { return }
        if canEnable { apply() }
    }

    private func apply() {
        guard let target = pinnedID, canEnable else { return }
        request += 1
        let token = request
        clearSwitchWarnings()
        switching = true
        services.apply { [weak self] outcome in
            guard let self, token == self.request else { return }
            _ = self.refresh(reloadCatalog: outcome == .missingSource)
            guard token == self.request, self.pinnedID == target else { return }
            self.switching = false
            if outcome != .success && (outcome != .secureInput || self.secureInput) {
                self.manualWarning = SwitchWarning(outcome: outcome)
            }
            self.updateNoticesAndDiagnostics()
        }
    }

    func setLanguage(_ code: String?) {
        _ = update { $0.language = L10n.normalized(code) }
    }

    func setDiagnosticMetadataEnabled(_ enabled: Bool) {
        services.setDiagnosticMetadataEnabled(enabled)
        _ = refresh(reloadCatalog: false)
    }

    /// The window and menu-bar panel share one request and a retryable error.
    func openDiagnosticLogs() {
        guard logFolder != .opening else { return }
        logFolder = .opening
        services.openLogFolder { [weak self] success in
            guard let self, self.logFolder == .opening else { return }
            self.logFolder = success ? .idle : .failed
            if !success && !self.isPreview {
                NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested,
                                     userInfo: [.announcement: L10n.text("warn.diagnostic-logs"),
                                                .priority: NSAccessibilityPriorityLevel.high.rawValue])
            }
        }
    }

    var setupSourceName: String? { setupSourceID.flatMap { sourcesByID[$0]?.name } }
    var isInitialSetup: Bool { needsOnboarding }
    var canFinishSetup: Bool { setupSourceName != nil && !configError && !loginBusy }

    /// This is a shortcut to the confirmation step, never permission to write settings.
    func confirmSetupChoice(_ id: String) {
        guard showsOnboarding, setupStep == 0, !loginBusy else { return }
        refresh()
        guard !configError, !id.isEmpty, sourcesByID[id] != nil else { return }
        setupSourceID = id
        setupStep = 1
    }

    func beginSetup() {
        refresh()
        prepareSetup()
    }

    private func prepareSetup() {
        guard !configError else { return }
        setupStep = 0
        setupSourceID = pinnedID
        setupKeepEnabled = pinnedID == nil ? true : enabled
        setupLoginRequested = nil
        showsOnboarding = true
        refreshLogin()
    }

    func skipSetup() {
        guard showsOnboarding, !loginBusy else { return }
        if needsOnboarding && !update({ $0.onboardingCompleted = true }) { return }
        showsOnboarding = false
    }

    func finishSetup() {
        guard showsOnboarding else { return }
        // Refresh the catalog at submission, since an input source can disappear while the wizard is open.
        refresh()
        guard canFinishSetup, let sourceID = setupSourceID else { return }
        let keep = setupKeepEnabled
        let login = setupLoginRequested
        // One transaction: Enforcer never sees a new target with stale enabled state.
        guard update({
            $0.sourceID = sourceID
            $0.enabled = keep
            $0.onboardingCompleted = true
        }) else { return }
        request += 1
        if switching { switching = false }
        showsOnboarding = false
        if keep { apply() }
        if let login { setLogin(login) }
    }

    func setLogin(_ on: Bool) {
        guard !loginBusy else { return }
        loginBusy = true
        loginRefresh += 1
        loginErrorDetail = nil
        let change = services.setLogin
        let check = services.loginEnabled
        let work = { () -> (Bool, String?) in
            do { try change(on); return (check(), nil) }
            catch { return (check(), String(describing: error)) }
        }
        let finish: ((Bool, String?)) -> Void = { [weak self] result in
            guard let self else { return }
            if self.loginEnabled != result.0 { self.loginEnabled = result.0 }
            self.loginBusy = false
            if let error = result.1 {
                self.loginErrorDetail = error
            }
            _ = self.refresh(reloadCatalog: false)
        }
        if isPreview { finish(work()) }
        else {
            DispatchQueue.global(qos: .utility).async {
                let result = work()
                DispatchQueue.main.async { finish(result) }
            }
        }
    }
}
