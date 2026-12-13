import Darwin
import Foundation
import XCTest
@testable import keypin

final class ConfigTests: XCTestCase {
    private var directory: URL!
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private func mode(_ url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try XCTUnwrap(attributes[.posixPermissions] as? Int)
    }

    func testMissingConfigurationIsPaused() throws {
        XCTAssertEqual(try ConfigStore.loadChecked(from: directory), .empty)
    }

    func testMissingDirectoryReadIsSideEffectFreeAndFirstSaveIsPrivate() throws {
        let folder = directory.appendingPathComponent("Application Support/KeyPin")
        XCTAssertEqual(try ConfigStore.loadChecked(from: folder), .empty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        try ConfigStore.write(.empty, to: folder)
        XCTAssertEqual(try mode(folder), 0o700)
        XCTAssertEqual(try mode(folder.appendingPathComponent("config.lock")), 0o600)
        XCTAssertEqual(try mode(folder.appendingPathComponent("config.json")), 0o600)
        try ConfigStore.mutate(in: folder) { $0.sourceID = "some.input" }
        XCTAssertEqual(try mode(folder.appendingPathComponent("config.json")), 0o600)
    }

    func testAliasedParentWorksWithAnExistingApplicationSupportDirectory() throws {
        let support = directory.appendingPathComponent("Application Support")
        let folder = support.appendingPathComponent("KeyPin")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        let alias = directory.appendingPathComponent("Support")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: support)
        let indirect = alias.appendingPathComponent("KeyPin")
        let config = Config(sourceID: "demo", enabled: true)
        try ConfigStore.write(config, to: indirect)
        XCTAssertEqual(try ConfigStore.loadChecked(from: folder), config)
        try ConfigStore.mutate(in: folder) { $0.language = "en" }
        XCTAssertEqual(try ConfigStore.loadChecked(from: indirect).language, "en")
        XCTAssertEqual(try mode(folder), 0o755)
        XCTAssertEqual(try mode(folder.appendingPathComponent("config.json")), 0o600)
    }

    func testOldPermissionsAreTightenedOnlyOnSaveAndIdempotentEditsDoNotReplaceTheFile() throws {
        let url = directory.appendingPathComponent("config.json")
        let original = Data(#"{"onboardingCompleted":true,"enabled":false,"extraField":"keep"}"#.utf8)
        try original.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        XCTAssertTrue(try ConfigStore.loadChecked(from: directory).onboardingCompleted)
        XCTAssertEqual(try mode(url), 0o644)
        try ConfigStore.mutate(in: directory) { $0.enabled = false }
        XCTAssertEqual(try mode(url), 0o600)
        let before = try FileManager.default.attributesOfItem(atPath: url.path)
        for _ in 0..<20 { try ConfigStore.mutate(in: directory) { $0.enabled = false } }
        let after = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual(before[.systemFileNumber] as? NSNumber, after[.systemFileNumber] as? NSNumber)
        XCTAssertEqual(before[.modificationDate] as? Date, after[.modificationDate] as? Date)
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    func testIdenticallySizedExternalEditIsObservedEvenWhenTimestampIsUnchanged() throws {
        let url = directory.appendingPathComponent("config.json")
        let first = Config(sourceID: "demo.a", enabled: true)
        let second = Config(sourceID: "demo.b", enabled: true)
        let a = try JSONEncoder().encode(first)
        let b = try JSONEncoder().encode(second)
        XCTAssertEqual(a.count, b.count)
        try a.write(to: url)
        let date = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]
        XCTAssertEqual(try ConfigStore.loadChecked(from: directory), first)
        try b.write(to: url)
        try FileManager.default.setAttributes([.modificationDate: XCTUnwrap(date)], ofItemAtPath: url.path)
        XCTAssertEqual(try ConfigStore.loadChecked(from: directory), second)
        try Data(repeating: 0, count: b.count).write(to: url)
        XCTAssertThrowsError(try ConfigStore.loadChecked(from: directory))
        try FileManager.default.removeItem(at: url)
        XCTAssertEqual(try ConfigStore.loadChecked(from: directory), .empty)
    }

    func testOversizedFileAndOversizedEditAreRejectedWithoutDataLoss() throws {
        let url = directory.appendingPathComponent("config.json")
        var atLimit = try JSONEncoder().encode(Config.empty)
        atLimit.append(Data(repeating: 0x20, count: ConfigStore.maximumBytes - atLimit.count))
        try atLimit.write(to: url)
        XCTAssertEqual(try ConfigStore.loadChecked(from: directory), .empty)
        atLimit.append(0x20)
        try atLimit.write(to: url)
        XCTAssertThrowsError(try ConfigStore.loadChecked(from: directory))
        let oversized = Config(sourceID: String(repeating: "a", count: ConfigStore.maximumBytes), enabled: true)
        let bytes = try JSONEncoder().encode(oversized)
        try bytes.write(to: url)
        XCTAssertThrowsError(try ConfigStore.loadChecked(from: directory)) { XCTAssertTrue($0 is DecodingError) }
        XCTAssertThrowsError(try ConfigStore.mutate(in: directory) { _ in XCTFail("Unexpected edit") })
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        try FileManager.default.removeItem(at: url)
        try ConfigStore.write(.empty, to: directory)
        XCTAssertThrowsError(try ConfigStore.write(oversized, to: directory))
        XCTAssertEqual(try ConfigStore.loadChecked(from: directory), .empty)
    }

    func testExternalReplacementDuringEditIsPreservedAndStagingFileIsRemoved() throws {
        let url = directory.appendingPathComponent("config.json")
        try ConfigStore.write(Config(sourceID: "initial", enabled: false), to: directory)
        let other = Config(sourceID: "elsewhere", enabled: true, language: "en")
        let bytes = try JSONEncoder().encode(other)
        XCTAssertThrowsError(try ConfigStore.mutate(in: directory) { config in
            config.sourceID = "mine"
            try bytes.write(to: url, options: .atomic)
        }) { XCTAssertEqual(($0 as? POSIXError)?.code, .EAGAIN) }
        XCTAssertEqual(try ConfigStore.loadChecked(from: directory), other)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted(),
                       ["config.json", "config.lock"])
    }

    func testIdempotentEditCannotReportAnOutdatedValueAfterAnExternalChange() throws {
        let config = Config(sourceID: "demo", enabled: true)
        try ConfigStore.write(config, to: directory)
        let file = directory.appendingPathComponent("config.json")
        XCTAssertThrowsError(try ConfigStore.mutate(in: directory) { _ in
            try JSONEncoder().encode(Config.empty).write(to: file, options: .atomic)
        }) { XCTAssertEqual(($0 as? POSIXError)?.code, .EAGAIN) }
        XCTAssertEqual(try ConfigStore.loadChecked(from: directory), .empty)
    }

    func testSymbolicLinkAndNonregularFilesAreNeverParsedOrReplaced() throws {
        let url = directory.appendingPathComponent("config.json")
        let original = directory.appendingPathComponent("original.json")
        let data = try JSONEncoder().encode(Config.empty)
        try data.write(to: original)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: original)
        XCTAssertThrowsError(try ConfigStore.loadChecked(from: directory))
        XCTAssertThrowsError(try ConfigStore.mutate(in: directory) { $0.enabled = true })
        XCTAssertEqual(try Data(contentsOf: original), data)
        try FileManager.default.removeItem(at: url)
        XCTAssertEqual(mkfifo(url.path, 0o600), 0)
        XCTAssertThrowsError(try ConfigStore.loadChecked(from: directory))
        XCTAssertThrowsError(try ConfigStore.write(.empty, to: directory))
    }

    func testBusyLockTimesOutAndAllowsRetry() throws {
        let lock = directory.appendingPathComponent("config.lock")
        let fd = open(lock.path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { return XCTFail("Could not create temporary lock") }
        defer { close(fd) }
        XCTAssertEqual(flock(fd, LOCK_EX | LOCK_NB), 0)
        let folder = try XCTUnwrap(directory)
        XCTAssertThrowsError(try ConfigStore.mutate(in: folder, wait: .milliseconds(0)) { _ in
            XCTFail("A busy file cannot be edited, even with an immediate deadline")
        }) { error in XCTAssertEqual((error as? POSIXError)?.code, .ETIMEDOUT) }
        let finished = expectation(description: "A stalled writer must not block indefinitely")
        DispatchQueue.global().async {
            defer { finished.fulfill() }
            do {
                try ConfigStore.mutate(in: folder) { $0.enabled = true }
                XCTFail("Unexpected edit while the configuration lock was held")
            } catch {
                XCTAssertEqual((error as? POSIXError)?.code, .ETIMEDOUT)
            }
        }
        wait(for: [finished], timeout: 4)
        XCTAssertEqual(flock(fd, LOCK_UN), 0)
        XCTAssertTrue(try ConfigStore.mutate(in: directory) { $0.enabled = true }.enabled)
    }

    func testConfigurationRoundTripRequiresCompletionState() throws {
        let config = Config(sourceID: "abc", enabled: false, language: "ja", onboardingCompleted: true)
        try ConfigStore.write(config, to: directory)
        XCTAssertEqual(try ConfigStore.loadChecked(from: directory), config)
        let incomplete = Data(#"{"sourceID":"abc","enabled":false}"#.utf8)
        try incomplete.write(to: directory.appendingPathComponent("config.json"))
        XCTAssertThrowsError(try ConfigStore.loadChecked(from: directory))
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("config.json")), incomplete)
    }

    func testMutationReadsLatestConfigurationAndPreservesOtherFields() throws {
        try ConfigStore.write(Config(sourceID: "abc", enabled: true, language: "ja"), to: directory)
        let result = try ConfigStore.mutate(in: directory) { $0.sourceID = "next" }
        XCTAssertEqual(result, Config(sourceID: "next", enabled: true, language: "ja"))
        XCTAssertEqual(try ConfigStore.loadChecked(from: directory), result)
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent("config.lock").path))
    }

    func testEditingKnownFieldsKeepsNewerSettingsAndCanStillClearAnOptionalValue() throws {
        let file = directory.appendingPathComponent("config.json")
        let original = Data(#"{"enabled":true,"onboardingCompleted":true,"language":"ja","future":{"active":true}}"#.utf8)
        try original.write(to: file)
        try ConfigStore.mutate(in: directory) { $0.enabled = false; $0.language = nil }
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        XCTAssertEqual(object?["future"] as? [String: Bool], ["active": true])
        XCTAssertEqual(object?["enabled"] as? Bool, false)
        XCTAssertNil(object?["language"])
    }

    func testMutationDoesNotEditOrOverwriteDamagedConfiguration() throws {
        let file = directory.appendingPathComponent("config.json")
        let damaged = Data("{ broken".utf8)
        try damaged.write(to: file)
        var editRan = false
        XCTAssertThrowsError(try ConfigStore.mutate(in: directory) { config in
            editRan = true
            config.enabled = true
        })
        XCTAssertFalse(editRan)
        XCTAssertThrowsError(try ConfigStore.write(.empty, to: directory))
        XCTAssertEqual(try Data(contentsOf: file), damaged)
    }

    func testConcurrentReadersSeeOnlyCompleteSnapshots() throws {
        let folder = try XCTUnwrap(directory)
        let first = Config(sourceID: "demo", enabled: true, language: "zh-Hans", onboardingCompleted: true)
        let second = Config(sourceID: "demo.other", enabled: false, language: "en")
        try ConfigStore.write(first, to: folder)
        DispatchQueue.concurrentPerform(iterations: 4) { worker in
            do {
                if worker == 0 {
                    for index in 0..<40 {
                        try ConfigStore.write(index.isMultiple(of: 2) ? second : first, to: folder)
                    }
                } else {
                    for _ in 0..<150 {
                        let snapshot = try ConfigStore.loadChecked(from: folder)
                        XCTAssertTrue(snapshot == first || snapshot == second)
                    }
                }
            } catch {
                XCTFail("Concurrent storage operation failed: \(error)")
            }
        }
        XCTAssertEqual(try ConfigStore.loadChecked(from: folder), first)
    }

    func testLockOpenFailurePropagatesWithoutChangingConfiguration() throws {
        let config = Config(sourceID: "abc", enabled: false)
        try ConfigStore.write(config, to: directory)
        let lock = directory.appendingPathComponent("config.lock")
        try FileManager.default.removeItem(at: lock)
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
        XCTAssertThrowsError(try ConfigStore.mutate(in: directory) { $0.enabled = true }) { error in
            XCTAssertEqual((error as NSError).domain, NSPOSIXErrorDomain)
        }
        XCTAssertEqual(try ConfigStore.loadChecked(from: directory), config)
    }

    func testWriteFailureReleasesLockForNextMutation() throws {
        let file = directory.appendingPathComponent("config.json")
        var injectedError: Error?
        XCTAssertThrowsError(try ConfigStore.mutate(in: directory) { config in
            config.enabled = true
            // Introduce the failure after a successful checked read, before atomic writing.
            do { try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false) }
            catch { injectedError = error }
        })
        XCTAssertNil(injectedError)
        try FileManager.default.removeItem(at: file)
        XCTAssertEqual(try ConfigStore.mutate(in: directory) { $0.enabled = true }.enabled, true)
    }

    func testConcurrentProcessesDoNotLoseReadModifyWriteUpdates() throws {
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/keypin/Config.swift")
        let workerSource = directory.appendingPathComponent("main.swift")
        let worker = directory.appendingPathComponent("config-worker")
        // Compile the actual production ConfigStore into an isolated test process.
        try """
        import Darwin
        import Foundation
        let directory = URL(fileURLWithPath: CommandLine.arguments[1])
        let iterations = Int(CommandLine.arguments[2])!
        do {
            for _ in 0..<iterations {
                // This worker deliberately holds the lock across a sleep on
                // each edit. The busy-lock test covers the production deadline.
                try ConfigStore.mutate(in: directory, wait: .seconds(8)) { config in
                    let count = Int(config.sourceID ?? "0")!
                    usleep(2_000) // Widen the race window while the transaction owns the lock.
                    config.sourceID = String(count + 1)
                }
            }
        } catch {
            fputs(String(describing: error), stderr)
            exit(1)
        }
        """.write(to: workerSource, atomically: true, encoding: .utf8)
        let compiler = Process()
        compiler.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        compiler.arguments = ["swiftc", source.path, workerSource.path, "-o", worker.path]
        try compiler.run()
        compiler.waitUntilExit()
        XCTAssertEqual(compiler.terminationStatus, 0)
        guard compiler.terminationStatus == 0 else { return }

        try ConfigStore.write(Config(sourceID: "0", enabled: true, language: "ko"), to: directory)
        let children = (0..<4).map { _ in Process() }
        defer { children.filter(\.isRunning).forEach { $0.terminate() } }
        for child in children {
            child.executableURL = worker
            child.arguments = [directory.path, "30"]
            try child.run()
        }
        let deadline = Date().addingTimeInterval(10)
        while children.contains(where: \.isRunning) && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        for child in children {
            XCTAssertFalse(child.isRunning, "Worker exceeded its test deadline")
            if child.isRunning { child.terminate() }
            child.waitUntilExit()
            XCTAssertEqual(child.terminationStatus, 0)
        }
        XCTAssertEqual(try ConfigStore.loadChecked(from: directory),
                       Config(sourceID: "120", enabled: true, language: "ko"))
    }

}
