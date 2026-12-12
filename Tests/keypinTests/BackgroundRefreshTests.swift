import AppKit
import XCTest
@testable import keypin

final class BackgroundRefreshTests: XCTestCase {
    private final class Session {
        var config = Config(sourceID: "source.199", enabled: true, language: "en", onboardingCompleted: true)
        var choices = (0..<200).map { InputChoice(id: "source.\($0)", name: "Source \($0)") }
        var current = InputChoice(id: "source.199", name: "Source 199")
        var secure = false
        var loadFailed = false
        var frontmostPID: Int32 = 42
        var now: TimeInterval = 0
        var reads = 0, scans = 0, samples = 0, secureChecks = 0, snapshots = 0, appLookups = 0
        var probes = 0, finds = 0
        var selections: [String] = []

        private func read() throws -> Config {
            reads += 1
            if loadFailed { throw CocoaError(.fileReadCorruptFile) }
            return config
        }

        lazy var enforcer = Enforcer(dependencies: EnforcementDependencies(
            config: { [unowned self] in (try? read()) ?? .empty },
            secureInput: { [unowned self] in secureChecks += 1; return secure },
            currentID: { [unowned self] in samples += 1; return current.id },
            find: { [unowned self] id in
                finds += 1
                return choices.contains(where: { $0.id == id }) ? EnforcementTarget(id: id, requiresFocus: false) : nil
            },
            select: { [unowned self] id in
                selections.append(id)
                if let choice = choices.first(where: { $0.id == id }) { current = choice }
                return 0
            },
            launchFocus: { _, _, _ in XCTFail("Unexpected focus request"); return {} },
            uptime: { [unowned self] in now },
            frontmostPID: { [unowned self] in appLookups += 1; return frontmostPID }))

        lazy var model = AppModel(services: AppServices(
            load: { [unowned self] in try read() }, save: { [unowned self] in config = $0 },
            choices: { [unowned self] in scans += 1; return choices },
            current: { [unowned self] in samples += 1; return current },
            loginEnabled: { false }, setLogin: { _ in XCTFail("Unexpected login change") },
            apply: { [unowned self] in enforcer.enforce(force: true, finish: $0) },
            secureInput: { [unowned self] in secureChecks += 1; return secure },
            isSwitching: { [unowned self] in enforcer.isSwitching },
            isConflictPaused: { [unowned self] in enforcer.isConflictPaused },
            recordDiagnostics: { [unowned self] _ in snapshots += 1 },
            uptime: { [unowned self] in now },
            sourceAvailable: { [unowned self] id in
                probes += 1
                return choices.contains(where: { $0.id == id })
            }), isPreview: true)

        init() {
            model.connect(to: enforcer)
            model.refresh()
            reads = 0; scans = 0; samples = 0; secureChecks = 0; snapshots = 0; appLookups = 0
        }
    }

    func testTenMinutesOfIdleChecks() {
        let session = Session()
        var changes = 0
        let observation = session.model.objectWillChange.sink { changes += 1 }
        for _ in 0..<300 {
            session.now += 2
            session.enforcer.kick()
        }
        // The previous independent model + enforcer callbacks did 1,800 reads,
        // 1,500 current and secure samples each, 1,200 snapshots and catalog
        // scans each, and 300 app lookups for this same sequence.
        XCTAssertEqual(session.reads, 300)
        XCTAssertEqual(session.samples, 300)
        XCTAssertEqual(session.secureChecks, 300)
        XCTAssertEqual(session.snapshots, 300)
        XCTAssertEqual(session.scans, 10)
        XCTAssertEqual(session.appLookups, 0)
        XCTAssertEqual(session.probes, 0)
        XCTAssertEqual(session.finds, 0)
        XCTAssertEqual(changes, 0)
        withExtendedLifetime(observation) {}
        XCTAssertEqual(session.model.runtimeState, .keeping)
        XCTAssertTrue(session.selections.isEmpty)
    }

    func testExternalPauseAndCorruptConfigPreventSwitchUntilRepaired() {
        let session = Session()
        session.current = session.choices[0]
        session.config.enabled = false
        session.enforcer.kick()
        XCTAssertEqual(session.model.runtimeState, .paused)
        session.config.enabled = true
        session.loadFailed = true
        session.enforcer.kick()
        XCTAssertEqual(session.model.runtimeState, .error)
        XCTAssertTrue(session.selections.isEmpty)
        session.loadFailed = false
        session.enforcer.kick()
        XCTAssertEqual(session.model.runtimeState, .keeping)
        XCTAssertEqual(session.selections, ["source.199"])
    }

    func testSecureInputAndUnavailableCurrentSourceWaitForFreshObservation() {
        let session = Session()
        session.current = session.choices[0]
        session.secure = true
        for _ in 0..<300 { session.enforcer.kick() }
        XCTAssertEqual(session.model.runtimeState, .secureInput)
        XCTAssertEqual(session.reads, 300)
        XCTAssertEqual(session.scans, 1)
        session.secure = false
        session.current = InputChoice(id: "", name: "")
        session.enforcer.kick()
        XCTAssertEqual(session.model.runtimeState, .waiting)
        XCTAssertTrue(session.selections.isEmpty)
        session.current = session.choices[0]
        session.enforcer.kick()
        XCTAssertEqual(session.selections, ["source.199"])
        XCTAssertEqual(session.model.runtimeState, .keeping)
        XCTAssertNil(session.model.warning)
    }

    func testWakeAndMissingTargetRefreshCatalogBeforeFallbackInterval() {
        let session = Session()
        let removed = session.choices.removeLast()
        session.current = session.choices[0]
        session.enforcer.kick(reloadCatalog: true)
        XCTAssertEqual(session.model.runtimeState, .missingSource)
        for _ in 0..<20 {
            session.now += 2
            session.enforcer.kick()
        }
        XCTAssertEqual(session.scans, 1)
        XCTAssertEqual(session.probes, 20)
        XCTAssertEqual(session.finds, 0)
        XCTAssertEqual(session.appLookups, 0)
        session.choices.append(removed)
        session.enforcer.kick()
        XCTAssertEqual(session.selections, [removed.id])
        XCTAssertEqual(session.model.runtimeState, .keeping)
    }

    func testAutomaticConflictBudgetSurvivesEchoesAndTracksRealAppChanges() {
        let session = Session()
        for _ in 0..<4 {
            session.current = session.choices[0]
            session.enforcer.kick()
            session.enforcer.kick()
            session.now += 1
        }
        XCTAssertEqual(session.selections.count, 3)
        XCTAssertEqual(session.model.runtimeState, .conflictPaused)
        session.frontmostPID += 1
        session.enforcer.kick()
        XCTAssertEqual(session.selections.count, 4)
        XCTAssertEqual(session.model.runtimeState, .keeping)
        session.now += 1
        session.enforcer.kick()
        session.now += AutomaticSwitchGuard.stableInterval
        session.enforcer.kick()
        let lookups = session.appLookups
        session.enforcer.kick()
        XCTAssertEqual(session.appLookups, lookups)
    }

    func testPausedMissingTargetSkipsProbesUntilResumeAndResumeUsesFreshCatalog() {
        let session = Session()
        let removed = session.choices.removeLast()
        session.current = session.choices[0]
        session.config.enabled = false
        session.enforcer.kick(reloadCatalog: true)
        XCTAssertTrue(session.model.targetMissing)
        XCTAssertEqual(session.model.runtimeState, .paused)
        for _ in 0..<300 {
            session.now += 2
            session.enforcer.kick()
        }
        XCTAssertEqual(session.scans, 11) // Initial wake + ten periodic checks
        XCTAssertEqual(session.probes, 0)
        XCTAssertEqual(session.finds, 0)
        XCTAssertEqual(session.appLookups, 0)
        XCTAssertTrue(session.selections.isEmpty)
        session.choices.append(removed)
        session.config.enabled = true
        session.enforcer.kick()
        XCTAssertEqual(session.selections, [removed.id])
        XCTAssertEqual(session.model.runtimeState, .keeping)
        XCTAssertEqual(session.probes, 0)
    }

    func testFailedSwitchLookupRevalidatesCatalogBeforePeriodicFallback() {
        let session = Session()
        session.current = session.choices[0]
        session.model.refresh()
        session.choices.removeLast()
        session.enforcer.kick()
        XCTAssertEqual(session.model.runtimeState, .missingSource)
        XCTAssertEqual(session.finds, 1)
        XCTAssertTrue(session.selections.isEmpty)
        session.enforcer.kick()
        XCTAssertEqual(session.finds, 1, "Subsequent checks should probe only the missing ID")
        XCTAssertEqual(session.probes, 1)
    }

    func testCatalogEventuallyRevalidatesEvenWithoutNotification() {
        let session = Session()
        session.choices.removeFirst()
        session.now = 59
        session.enforcer.kick()
        XCTAssertEqual(session.scans, 0)
        session.now = 60
        session.enforcer.kick()
        XCTAssertEqual(session.scans, 1)
        XCTAssertEqual(session.model.sources, session.choices)
    }

    @MainActor
    func testNotificationBurstDoesOneCheckAndPreservesWakeRefresh() async {
        let session = Session()
        let refreshed = expectation(description: "Combined check reached the model")
        let callback = session.enforcer.onPoll
        session.enforcer.onPoll = { reload in
            XCTAssertTrue(reload)
            let observation = callback?(reload)
            refreshed.fulfill()
            return observation
        }
        for i in 0..<500 { session.enforcer.scheduleCheck(reloadCatalog: i == 3) }
        await fulfillment(of: [refreshed], timeout: 2)
        XCTAssertEqual(session.scans, 1)
        XCTAssertEqual(session.reads, 1)
        XCTAssertEqual(session.samples, 1)
    }
}
