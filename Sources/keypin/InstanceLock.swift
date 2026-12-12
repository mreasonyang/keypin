import Foundation
import Darwin

/// Only the long-lived GUI acquires this lock. The nested focus helper has a separate bundle ID.
final class InstanceLock {
    private var descriptor: Int32 = -1

    /// Observe the GUI's exclusive lock without creating a file or becoming its owner.
    static func isHeld(at url: URL) throws -> Bool {
        // A probe needs just one read-only descriptor. In particular, an
        // absent GUI should not require opening or creating its directory.
        guard let file = try AppFiles.openForReading(url.path) else { return false }
        defer { close(file.fd) }
        return try !tryLock(file.fd, mode: LOCK_SH)
    }

    func acquire(at url: URL, onContention: () -> Void = { usleep(1_000) }) throws -> Bool {
        guard descriptor < 0 else { return false }
        let folder = try AppFiles.openDirectory(url.deletingLastPathComponent(), create: true)
        defer { close(folder) }
        let fd = try AppFiles.openLock(url.lastPathComponent, in: folder)
        defer { if descriptor != fd { close(fd) } }
        // A simultaneous CLI status probe briefly holds a shared lock. Give
        // it a chance to close before treating it as another GUI instance.
        for attempt in 0...3 {
            if try Self.tryLock(fd, mode: LOCK_EX) {
                descriptor = fd
                return true
            }
            if attempt < 3 { onContention() }
        }
        return false
    }

    private static func tryLock(_ fd: Int32, mode: Int32) throws -> Bool {
        while flock(fd, mode | LOCK_NB) != 0 {
            let code = errno
            if code == EINTR { continue }
            if code == EWOULDBLOCK { return false }
            throw AppFiles.error(code)
        }
        return true
    }

    deinit { if descriptor >= 0 { close(descriptor) } }
}
