import Darwin
import Foundation
import os

struct Config: Codable, Equatable {
    var sourceID: String?
    var enabled: Bool
    var language: String? = nil
    var onboardingCompleted = false
    var needsOnboarding: Bool { !onboardingCompleted }
    static let empty = Config(sourceID: nil, enabled: false, language: nil)
    enum CodingKeys: String, CodingKey { case sourceID, enabled, language, onboardingCompleted }
}

enum ConfigStore {
    static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/KeyPin")
    static let file = directory.appendingPathComponent("config.json")
    static let changed = Notification.Name("app.keypin.configChanged")
    static let openWindow = Notification.Name("app.keypin.openWindow")

    // The current format is four small scalar values. Allow ample space for future
    // fields while bounding both reads on the GUI thread and the single-entry cache.
    static let maximumBytes = 64 * 1024
    private static let decoded = OSAllocatedUnfairLock<(data: Data, config: Config)?>(initialState: nil)

    /// Background enforcement fails closed. Editors use loadChecked so a damaged file is never overwritten.
    static func load() -> Config { (try? loadChecked()) ?? .empty }

    static func loadChecked(from directory: URL = directory) throws -> Config {
        let folder: Int32
        do { folder = try AppFiles.openDirectory(directory) }
        catch let error as POSIXError where error.code == .ENOENT { return .empty }
        defer { close(folder) }
        return try read(in: folder)?.config ?? .empty
    }

    /// Always read the bytes. A user can edit a file in place or restore an old
    /// timestamp, so file identity, size and timestamps alone cannot certify a hit.
    private static func read(in directory: Int32) throws -> (config: Config, data: Data, mode: mode_t)? {
        guard let file = try AppFiles.openForReading("config.json", in: directory) else { return nil }
        defer { close(file.fd) }
        guard file.info.st_size >= 0, file.info.st_size <= maximumBytes else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Invalid configuration size."))
        }
        // The extra byte detects growth after fstat. Do not accept a valid JSON
        // prefix of a longer file, or retry an unbounded stream of changes.
        let size = Int(file.info.st_size)
        var data = Data(count: size + 1)
        try data.withUnsafeMutableBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let n = Darwin.read(file.fd, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                if n == -1 && errno == EINTR { continue }
                guard n >= 0 else { throw AppFiles.error() }
                if n == 0 { break }
                offset += n
            }
            guard offset == size else { throw POSIXError(.EAGAIN) }
        }
        data.removeLast()
        let value = try decoded.withLock { [data] entry in
            if let entry, entry.data == data { return entry.config }
            let config = try JSONDecoder().decode(Config.self, from: data)
            entry = (data, config)
            return config
        }
        return (value, data, file.info.st_mode)
    }

    /// Apply an edit to the latest disk state under one cross-process transaction.
    @discardableResult
    static func update(wait: DispatchTimeInterval = .milliseconds(750),
                       _ edit: (inout Config) throws -> Void) throws -> Config {
        let config = try mutate(in: directory, wait: wait, edit: edit)
        DistributedNotificationCenter.default().post(name: changed, object: nil)
        return config
    }

    /// Isolated directory variant; intentionally sends no distributed notification.
    @discardableResult
    static func mutate(in directory: URL, wait: DispatchTimeInterval = .milliseconds(750),
                       edit: (inout Config) throws -> Void) throws -> Config {
        let folder = try AppFiles.openDirectory(directory, create: true)
        defer { close(folder) }
        // Atomic replacement changes config.json's inode. The persistent sibling
        // serializes edits, even between older and newer KeyPin processes.
        let lock = try AppFiles.openLock("config.lock", in: folder)
        defer { close(lock) }
        try lockForEditing(lock, wait: wait)
        let original = try read(in: folder)
        var config = original?.config ?? .empty
        try edit(&config)
        let data: Data
        if let original, config == original.config {
            // Preserve the bytes of older files. Tighten permissions on the first
            // save, but avoid replacing already-private files for idempotent edits.
            if original.mode & 0o777 == 0o600 {
                try verifyUnchanged(original.data, in: folder)
                return config
            }
            data = original.data
        } else {
            data = try encode(config, preserving: original?.data)
        }
        guard data.count <= maximumBytes else { throw POSIXError(.EFBIG) }
        try replace(data, in: folder, original: original?.data)
        return config
    }

    /// Write a complete configuration. Edits to existing state use update instead.
    static func save(_ config: Config) throws {
        try write(config, to: directory)
        DistributedNotificationCenter.default().post(name: changed, object: nil)
    }

    static func write(_ config: Config, to directory: URL) throws {
        try mutate(in: directory) { $0 = config }
    }

    /// An older CLI may be used with a newer app. Carry unknown settings forward
    /// while still allowing an optional known value to be cleared.
    private static func encode(_ config: Config, preserving original: Data?) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(config)
        guard let original, let object = try JSONSerialization.jsonObject(with: original) as? [String: Any] else {
            return data
        }
        let additional = object.filter { Config.CodingKeys(rawValue: $0.key) == nil }
        guard !additional.isEmpty, let values = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return data
        }
        return try JSONSerialization.data(withJSONObject: additional.merging(values) { _, new in new },
                                          options: [.prettyPrinted, .sortedKeys])
    }

    private static func lockForEditing(_ fd: Int32, wait: DispatchTimeInterval) throws {
        // A suspended peer must not leave an interactive command waiting forever.
        let deadline = DispatchTime.now() + wait
        var delay: useconds_t = 500
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            guard code == EWOULDBLOCK || code == EINTR else { throw AppFiles.error(code) }
            guard DispatchTime.now() < deadline else { throw POSIXError(.ETIMEDOUT) }
            usleep(delay)
            delay = min(delay * 2, 8_000)
        }
    }

    private static func verifyUnchanged(_ original: Data?, in directory: Int32) throws {
        // External editors don't participate in KeyPin's advisory lock.
        guard try read(in: directory)?.data == original else { throw POSIXError(.EAGAIN) }
    }

    private static func replace(_ data: Data, in directory: Int32, original: Data?) throws {
        // Create the private temporary file in the same directory as its final
        // name, so replacement is atomic and no partially written file is visible.
        let name = ".config-\(UUID().uuidString).tmp"
        let fd = openat(directory, name, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw AppFiles.error() }
        do {
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            try handle.write(contentsOf: data)
            try handle.close()
            try verifyUnchanged(original, in: directory)
            guard renameat(directory, name, directory, "config.json") == 0 else { throw AppFiles.error() }
        } catch {
            unlinkat(directory, name, 0)
            throw error
        }
    }
}

/// Shared open policy for the per-user configuration and its two coordination files.
enum AppFiles {
    static func error(_ code: Int32 = errno) -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }

    private static let flags = O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW

    static func openDirectory(_ url: URL, create: Bool = false) throws -> Int32 {
        let path = url.path
        func openExisting() -> Int32 {
            // Prefer lookup-only access. Keep the same no-follow policy on
            // systems and volumes that do not support search-only descriptors.
            let fd = open(path, O_SEARCH | flags)
            guard fd < 0, errno == EINVAL || errno == ENOTSUP else { return fd }
            return open(path, O_DIRECTORY | O_RDONLY | flags)
        }
        var fd = openExisting()
        if fd < 0, errno == ENOENT, create {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            fd = openExisting()
        }
        guard fd >= 0 else { throw error() }
        return fd
    }

    static func openForReading(_ name: String, in directory: Int32 = AT_FDCWD) throws -> (fd: Int32, info: stat)? {
        let fd = directory == AT_FDCWD ? open(name, O_RDONLY | flags) : openat(directory, name, O_RDONLY | flags)
        if fd < 0, errno == ENOENT { return nil }
        return try checkedFile(fd, lock: false)
    }

    static func openLock(_ name: String, in directory: Int32) throws -> Int32 {
        let fd = openat(directory, name, O_RDWR | O_CREAT | flags, 0o600)
        return try checkedFile(fd, lock: true).fd
    }

    private static func checkedFile(_ fd: Int32, lock: Bool) throws -> (fd: Int32, info: stat) {
        guard fd >= 0 else { throw error() }
        do {
            var info = stat()
            guard fstat(fd, &info) == 0 else { throw error() }
            // A concurrent rename can unlink an already-open read-only snapshot.
            guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
                  info.st_nlink == 1 || (!lock && info.st_nlink == 0) else { throw POSIXError(.EINVAL) }
            if lock, info.st_mode & 0o777 != 0o600, fchmod(fd, 0o600) != 0 { throw error() }
            return (fd, info)
        } catch {
            close(fd)
            throw error
        }
    }
}
