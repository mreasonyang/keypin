import AppKit
import Carbon
import Darwin
import Foundation

enum SwitchOutcome: Equatable {
    case success
    case secureInput
    case missingSource
    case failed(String)
    /// A newer request replaced this one, or automatic switching is paused.
    case busy
}

struct EnforcementTarget {
    let id: String
    let requiresFocus: Bool
}

enum FocusProcessResult: Equatable {
    case exited(Int32)
    case timedOut
    case cancelled
}

/// All system mutations are behind injected closures so unit tests never change input methods.
struct EnforcementDependencies {
    var config: () -> Config
    var secureInput: () -> Bool
    var currentID: () -> String
    var find: (String) -> EnforcementTarget?
    var select: (String) -> Int32
    var launchFocus: (String, Bool, @escaping (FocusProcessResult) -> Void) throws -> (() -> Void)
    var now: () -> Date = Date.init
    var uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var frontmostPID: () -> Int32? = { nil }
    var recordDiagnostics: (DiagnosticSwitch) -> Void = { _ in }

    static var live: EnforcementDependencies {
        EnforcementDependencies(
            config: ConfigStore.load,
            secureInput: { IsSecureEventInputEnabled() },
            currentID: { Catalog.current().id },
            find: { id in
                Catalog.find(id).map { EnforcementTarget(id: $0.id, requiresFocus: $0.isCJKV) }
            },
            select: { id in
                guard let target = Catalog.find(id) else { return Int32(paramErr) }
                return TISSelectInputSource(target.ref)
            },
            launchFocus: { id, automatic, completion in
                let job = FocusProcessJob(completion: completion)
                try job.start(id: id, automatic: automatic)
                return { job.cancel() }
            },
            frontmostPID: {
                guard let app = NSWorkspace.shared.frontmostApplication,
                      app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                      app.bundleIdentifier != FocusHelperLocation.bundleIdentifier else { return nil }
                return app.processIdentifier
            },
            recordDiagnostics: { RuntimeDiagnostics.shared.recordSwitch($0) }
        )
    }
}

/// Wait for the actual child exit; the cancellation closure keeps this job alive.
final class FocusProcessJob {
    private let process = Process()
    private var completion: ((FocusProcessResult) -> Void)?
    private var deadline: DispatchWorkItem?
    private var stopReason: FocusProcessResult?
    private let timeoutInterval: TimeInterval

    init(timeout: TimeInterval = 3, completion: @escaping (FocusProcessResult) -> Void) {
        self.timeoutInterval = timeout
        self.completion = completion
    }

    func start(id: String, automatic: Bool) throws {
        let executable = try FocusHelperLocation.executable(in: L10n.appBundle)
        try start(executable: executable, arguments: ["focus", id] + (automatic ? ["--automatic"] : []))
    }

    /// This overload also lets process-lifecycle tests use a harmless isolated child.
    func start(executable: URL, arguments: [String]) throws {
        process.executableURL = executable
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] process in
            let status = process.terminationStatus
            DispatchQueue.main.async { self?.finish(status: status) }
        }
        try process.run()
        let timeout = DispatchWorkItem { [weak self] in self?.stop(.timedOut) }
        deadline = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + timeoutInterval, execute: timeout)
    }

    func cancel() { stop(.cancelled) }

    private func stop(_ reason: FocusProcessResult) {
        guard completion != nil, stopReason == nil else { return }
        stopReason = reason
        guard process.isRunning else { return }
        process.terminate()
        // A wedged AppKit child must not keep later manual requests queued forever.
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(300)) { [self] in
            guard process.isRunning else { return }
            kill(process.processIdentifier, SIGKILL)
        }
    }

    private func finish(status: Int32) {
        deadline?.cancel()
        deadline = nil
        let callback = completion
        completion = nil
        callback?(stopReason ?? .exited(status))
    }
}

/// One main-thread sample shared between the menu and passive enforcement.
/// A sample can rule out a switch but never authorize a mutation on its own.
struct EnforcementObservation {
    let config: Config
    let currentID: String
    let secureInput: Bool
    let targetMissing: Bool
}

final class Enforcer: NSObject {
    static let shared = Enforcer()
    var onPoll: ((_ reloadCatalog: Bool) -> EnforcementObservation?)?
    var onUpdate: (() -> Void)?
    var onAutomaticOutcome: ((SwitchOutcome) -> Void)?

    private struct Request {
        let token = UUID()
        let target: String
        let force: Bool
        let finish: ((SwitchOutcome) -> Void)?
    }

    private let dependencies: EnforcementDependencies
    private var active: Request?
    private var pending: Request?
    private var cancelActive: (() -> Void)?
    private var activeCancelled = false
    private var completionDepth = 0
    private var ignoreActivationUntil = Date.distantPast
    private var nextFocusAt = Date.distantPast
    private var automaticGuard = AutomaticSwitchGuard()
    private var started = false
    private var workspaceObservers: [NSObjectProtocol] = []
    private var timer: Timer?
    private let checks = DispatchSource.makeUserDataOrSource(queue: .main)

    init(dependencies: EnforcementDependencies = .live) {
        self.dependencies = dependencies
        super.init()
        checks.setEventHandler { [weak self] in
            guard let self else { return }
            self.kick(reloadCatalog: self.checks.data & 2 != 0)
        }
        checks.activate()
    }

    deinit {
        if started {
            DistributedNotificationCenter.default().removeObserver(self)
            workspaceObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        }
        timer?.invalidate()
        checks.cancel()
        if !activeCancelled { cancelActive?() }
    }

    var suppressesActivation: Bool { dependencies.now() < ignoreActivationUntil }
    var isSwitching: Bool { active != nil }
    var isConflictPaused: Bool { automaticGuard.isPaused(at: dependencies.uptime()) }

    /// Do not cancel any subsequent one-time selection made while paused.
    func cancelManualRequests() {
        cancelRequests { $0.force }
    }

    func cancelForPause() {
        automaticGuard.reset()
        cancelRequests { _ in true }
    }

    /// Keep the active slot until the child exits, so a replacement cannot overlap it.
    private func cancelRequests(where matches: (Request) -> Bool) {
        let queued = pending.flatMap { matches($0) ? $0 : nil }
        if queued != nil { pending = nil }
        if let active, matches(active) { cancelCurrent() }
        queued?.finish?(.busy)
    }

    private func cancelCurrent() {
        guard active != nil, !activeCancelled else { return }
        activeCancelled = true
        cancelActive?()
    }

    func start() {
        guard !started else { return }
        started = true
        let center = DistributedNotificationCenter.default()
        center.addObserver(self, selector: #selector(inputSourceChanged),
                           name: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
                           object: nil, suspensionBehavior: .deliverImmediately)
        center.addObserver(self, selector: #selector(configChanged), name: ConfigStore.changed,
                           object: nil, suspensionBehavior: .deliverImmediately)
        let workspace = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(workspace.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.scheduleCheck(reloadCatalog: true) })
        workspaceObservers.append(workspace.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let self else { return }
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app?.processIdentifier == ProcessInfo.processInfo.processIdentifier { return }
            if self.suppressesActivation { return }
            self.scheduleCheck()
        })
        // Secure input can end without an app/input-source notification, even
        // while paused. Let the system batch the two-second safety check.
        let timer = Timer(fire: Date(timeIntervalSinceNow: 2), interval: 2, repeats: true) { [weak self] _ in
            self?.scheduleCheck()
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    @objc private func inputSourceChanged() { scheduleCheck() }
    @objc private func configChanged() { scheduleCheck() }

    /// Coalesce same-turn notifications before queueing UI work. OR preserves
    /// a wake request even if followed immediately by many ordinary events.
    func scheduleCheck(reloadCatalog: Bool = false) {
        checks.or(data: reloadCatalog ? 2 : 1)
    }

    func kick(reloadCatalog: Bool = false) {
        let sample = onPoll?(reloadCatalog)
        if sample == nil { onUpdate?() }
        submit(force: false, sample: sample, finish: nil)
    }

    /// Manual requests always produce a result. A newer manual choice replaces only queued work.
    func enforce(force: Bool, finish: ((SwitchOutcome) -> Void)? = nil) {
        submit(force: force, sample: nil, finish: finish)
    }

    private func submit(force: Bool, sample: EnforcementObservation?, finish: ((SwitchOutcome) -> Void)?) {
        let config = sample?.config ?? dependencies.config()
        let wasPaused = isConflictPaused
        let matches = sample?.currentID == config.sourceID
        let unavailable = sample?.currentID.isEmpty == true || sample?.targetMissing == true
        let maySwitch = !matches && !unavailable && sample?.secureInput != true
        let needsPID = config.enabled && (automaticGuard.hasHistory || maySwitch)
        automaticGuard.updateContext(target: config.sourceID, enabled: config.enabled,
                                     appPID: needsPID ? dependencies.frontmostPID() : nil)
        if !force && !config.enabled {
            cancelRequests { !$0.force }
            finish?(.success)
            return
        }
        guard let target = config.sourceID, !target.isEmpty else {
            dependencies.recordDiagnostics(DiagnosticSwitch(automatic: !force, outcome: .missingSource))
            finish?(.missingSource)
            return
        }
        // A passive check often has nothing to do. Avoid manufacturing a
        // request and re-reading the same state through completion callbacks.
        if let sample, active == nil, completionDepth == 0, !maySwitch || isConflictPaused {
            automaticGuard.observeCurrent(matchesTarget: matches, at: dependencies.uptime())
            if wasPaused != isConflictPaused { onUpdate?() }
            guard !isConflictPaused else { return }
            let outcome: SwitchOutcome
            if sample.secureInput { outcome = .secureInput }
            else if sample.targetMissing { outcome = .missingSource }
            else if matches { outcome = .success }
            else { return }
            dependencies.recordDiagnostics(DiagnosticSwitch(automatic: true, outcome: outcome))
            onAutomaticOutcome?(outcome)
            return
        }
        let request = Request(target: target, force: force, finish: finish)
        if active != nil || completionDepth > 0 {
            // Passive notifications must not displace an explicit selection already waiting.
            if !force && (active?.target == target || pending?.force == true) {
                finish?(.busy)
                return
            }
            let displaced = pending
            pending = request
            // Finish callbacks may enqueue an even newer choice. Publish this request first,
            // then only cancel for it if that callback has not already replaced it.
            displaced?.finish?(.busy)
            if pending?.token == request.token, let active, active.target != target { cancelCurrent() }
            return
        }
        execute(request)
    }

    private func execute(_ request: Request) {
        active = request
        let config = dependencies.config()
        guard config.sourceID == request.target, request.force || config.enabled else {
            complete(request, .busy)
            return
        }
        if request.force { automaticGuard.reset() }
        let currentID = dependencies.currentID()
        let currentMatches = currentID == request.target
        automaticGuard.observeCurrent(matchesTarget: currentMatches, at: dependencies.uptime())
        if !request.force && isConflictPaused {
            complete(request, .busy)
            return
        }
        guard !dependencies.secureInput() else {
            complete(request, .secureInput)
            return
        }
        guard FocusHelper.canSelect(currentID: currentID, automatic: !request.force) else {
            complete(request, .busy)
            return
        }
        guard !currentMatches else {
            complete(request, .success)
            return
        }
        guard let target = dependencies.find(request.target) else {
            complete(request, .missingSource)
            return
        }
        if target.requiresFocus {
            guard request.force || dependencies.now() >= nextFocusAt else {
                complete(request, .busy)
                return
            }
        }
        // Lookup may block on an input method. Recheck immediately before
        // committing the change, including after a queued request resumes.
        guard !activeCancelled, FocusHelper.requestIsCurrent(id: target.id, automatic: !request.force,
                                                            config: dependencies.config()) else {
            complete(request, .busy)
            return
        }
        guard !dependencies.secureInput() else {
            complete(request, .secureInput)
            return
        }
        if !request.force {
            let latestID = dependencies.currentID()
            guard !latestID.isEmpty, latestID != request.target else {
                complete(request, latestID.isEmpty ? .busy : .success)
                return
            }
        }
        guard request.force || automaticGuard.permitsAttempt(at: dependencies.uptime()) else {
            complete(request, .busy)
            return
        }
        ignoreActivationUntil = dependencies.now().addingTimeInterval(1)
        if target.requiresFocus {
            nextFocusAt = dependencies.now().addingTimeInterval(3)
            do {
                let cancellation = try dependencies.launchFocus(target.id, !request.force) { [weak self] result in
                    self?.helperFinished(request, result: result)
                }
                if active?.token == request.token {
                    cancelActive = cancellation
                    if activeCancelled { cancellation() }
                }
                onUpdate?()
            } catch {
                complete(request, .failed(L10n.format("enf.focus", error.localizedDescription)), reason: .launchFailed)
            }
            return
        }
        let status = dependencies.select(target.id)
        if status != noErr {
            complete(request, .failed(L10n.format("enf.switch", target.id, status)), reason: .selectionFailed, statusCode: status)
        } else if dependencies.currentID() != target.id {
            complete(request, .failed(L10n.format("enf.unconfirmed", target.id)), reason: .unconfirmed)
        } else {
            complete(request, .success)
        }
    }

    private func helperFinished(_ request: Request, result: FocusProcessResult) {
        guard active?.token == request.token else { return }
        guard !activeCancelled else {
            complete(request, .busy, reason: .helperCancelled)
            return
        }
        let config = dependencies.config()
        guard config.sourceID == request.target, request.force || config.enabled else {
            complete(request, .busy)
            return
        }
        switch result {
        case .cancelled: complete(request, .busy, reason: .helperCancelled)
        case .timedOut: complete(request, .failed(L10n.text("enf.timeout")), reason: .helperTimeout)
        case .exited(FocusHelper.secureExit): complete(request, .secureInput, reason: .helperExit, statusCode: FocusHelper.secureExit)
        case .exited(FocusHelper.staleExit): complete(request, .busy, reason: .helperExit, statusCode: FocusHelper.staleExit)
        case .exited(FocusHelper.missingExit): complete(request, .missingSource, reason: .helperExit, statusCode: FocusHelper.missingExit)
        case .exited(let status) where status != 0:
            complete(request, .failed(L10n.format("enf.helper-exit", status)), reason: .helperExit, statusCode: status)
        case .exited:
            let outcome: SwitchOutcome = dependencies.currentID() == request.target
                ? .success : .failed(L10n.format("enf.unconfirmed", request.target))
            complete(request, outcome, reason: outcome == .success ? .helperExit : .unconfirmed, statusCode: 0)
        }
    }

    private func complete(_ request: Request, _ outcome: SwitchOutcome,
                          reason: DiagnosticSwitch.Reason? = nil, statusCode: Int32? = nil) {
        guard active?.token == request.token else { return }
        completionDepth += 1
        active = nil
        cancelActive = nil
        activeCancelled = false
        onUpdate?()
        dependencies.recordDiagnostics(DiagnosticSwitch(automatic: !request.force, outcome: outcome,
                                                        reason: reason, statusCode: statusCode))
        if !request.force && outcome != .busy { onAutomaticOutcome?(outcome) }
        request.finish?(outcome)
        completionDepth -= 1
        // Leave pending visible during callbacks so pause can cancel it, and a reentrant
        // selection can replace it. Start only the request still queued after they unwind.
        if completionDepth == 0, active == nil, let next = pending {
            pending = nil
            execute(next)
        }
    }
}
