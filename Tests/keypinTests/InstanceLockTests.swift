import Darwin
import Foundation
import XCTest
@testable import keypin

final class InstanceLockTests: XCTestCase {
    func testReadOnlyProbeDoesNotCreateMissingDirectoryAndTracksLockRelease() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("gui.lock")
        XCTAssertFalse(try InstanceLock.isHeld(at: path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        var owner: InstanceLock? = InstanceLock()
        XCTAssertTrue(try owner!.acquire(at: path))
        XCTAssertTrue(try InstanceLock.isHeld(at: path))
        XCTAssertTrue(try InstanceLock.isHeld(at: path))
        owner = nil
        XCTAssertFalse(try InstanceLock.isHeld(at: path))
        let nextOwner = InstanceLock()
        XCTAssertTrue(try nextOwner.acquire(at: path), "The probe must not keep the lock")
    }

    func testOnlyOneGUIOwnsLockAndExitReleasesIt() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("gui.lock")
        var first: InstanceLock? = InstanceLock()
        XCTAssertTrue(try first!.acquire(at: path))
        let second = InstanceLock()
        XCTAssertFalse(try second.acquire(at: path))
        first = nil
        XCTAssertTrue(try second.acquire(at: path))
    }

    func testLaunchCanOutliveAConcurrentReadOnlyStatusProbe() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("gui.lock")
        let probe = open(path.path, O_RDONLY | O_CREAT, 0o600)
        guard probe >= 0 else { return XCTFail("Could not open fixture") }
        defer { close(probe) }
        XCTAssertEqual(flock(probe, LOCK_SH | LOCK_NB), 0)
        var waits = 0
        let owner = InstanceLock()
        XCTAssertTrue(try owner.acquire(at: path) {
            waits += 1
            XCTAssertEqual(flock(probe, LOCK_UN), 0)
        })
        XCTAssertEqual(waits, 1)
        XCTAssertTrue(try InstanceLock.isHeld(at: path))
        waits = 0
        XCTAssertFalse(try InstanceLock().acquire(at: path) { waits += 1 })
        XCTAssertEqual(waits, 3, "A second GUI must yield after a bounded wait")
    }

    func testAnOwnerCannotAccidentallyTransferItsLockToAnotherFile() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = directory.appendingPathComponent("gui.lock")
        let other = directory.appendingPathComponent("other.lock")
        var owner: InstanceLock? = InstanceLock()
        XCTAssertTrue(try owner!.acquire(at: first))
        XCTAssertFalse(try owner!.acquire(at: other))
        XCTAssertTrue(try InstanceLock.isHeld(at: first))
        XCTAssertFalse(FileManager.default.fileExists(atPath: other.path))
        owner = nil
        XCTAssertFalse(try InstanceLock.isHeld(at: first))
    }

    func testReadOnlyProbeLeavesPermissionsAloneAndExclusiveAcquisitionMakesLockPrivate() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("gui.lock")
        try Data().write(to: path)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path.path)
        XCTAssertFalse(try InstanceLock.isHeld(at: path))
        let before = try FileManager.default.attributesOfItem(atPath: path.path)
        XCTAssertEqual(before[.posixPermissions] as? Int, 0o644)
        let owner = InstanceLock()
        XCTAssertTrue(try owner.acquire(at: path))
        let after = try FileManager.default.attributesOfItem(atPath: path.path)
        XCTAssertEqual(after[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(before[.systemFileNumber] as? NSNumber, after[.systemFileNumber] as? NSNumber)
    }

    func testNonRegularFileIsRejectedWithoutWaitingForAPeer() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("gui.lock")
        XCTAssertEqual(mkfifo(file.path, 0o600), 0)
        XCTAssertThrowsError(try InstanceLock.isHeld(at: file))
        XCTAssertThrowsError(try InstanceLock().acquire(at: file))
    }

    func testLockRefusesSymbolicLink() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let target = directory.appendingPathComponent("target")
        try Data("preserve".utf8).write(to: target)
        let link = directory.appendingPathComponent("gui.lock")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        XCTAssertThrowsError(try InstanceLock().acquire(at: link))
        XCTAssertThrowsError(try InstanceLock.isHeld(at: link))
        XCTAssertEqual(try Data(contentsOf: target), Data("preserve".utf8))
    }
    func testProbeRejectsDirectoryAtLockPath() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        XCTAssertThrowsError(try InstanceLock.isHeld(at: directory))
    }
}
