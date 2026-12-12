import Darwin
import Foundation

/// Use the production storage paths with a disposable directory and synthetic settings.
/// Report process CPU separately from elapsed time, which includes disk and scheduling delays.
struct StorageBench {
    private static func cpuMicroseconds() -> Double {
        var usage = rusage()
        precondition(getrusage(RUSAGE_SELF, &usage) == 0)
        let user = Double(usage.ru_utime.tv_sec) * 1_000_000 + Double(usage.ru_utime.tv_usec)
        let kernel = Double(usage.ru_stime.tv_sec) * 1_000_000 + Double(usage.ru_stime.tv_usec)
        return user + kernel
    }

    @inline(never)
    private static func measure(count: Int, hits: Int, _ operation: () throws -> Bool) throws -> [String: Any] {
        // Warm up twice so a toggle returns to its initial state.
        _ = try operation()
        _ = try operation()
        var cpu: [Double] = []
        var elapsed: [Double] = []
        for _ in 0..<7 {
            try autoreleasepool {
                var checksum = 0
                let startCPU = cpuMicroseconds()
                let start = DispatchTime.now().uptimeNanoseconds
                for _ in 0..<count {
                    if try operation() { checksum += 1 }
                }
                let duration = DispatchTime.now().uptimeNanoseconds - start
                let spent = cpuMicroseconds() - startCPU
                precondition(checksum == hits, "Unexpected operation result")
                elapsed.append(Double(duration) / 1_000 / Double(count))
                cpu.append(spent / Double(count))
            }
        }
        return ["count": count, "hits": hits,
                "cpu": ["median": cpu.sorted()[cpu.count / 2], "samples": cpu],
                "elapsed": ["median": elapsed.sorted()[elapsed.count / 2], "samples": elapsed]]
    }

    static func run() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent("KeyPin-Storage-\(UUID().uuidString)")
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: directory) }
        let config = Config(sourceID: "demo.us", enabled: true, language: "zh-Hans", onboardingCompleted: true)
        let missing = directory.appendingPathComponent("missing")
        let lock = directory.appendingPathComponent("gui.lock")
        try ConfigStore.write(config, to: directory)
        var results: [String: Any] = ["unit": "microseconds per operation"]
        results["read"] = try measure(count: 3_000, hits: 3_000) {
            try ConfigStore.loadChecked(from: directory) == config
        }
        results["unchanged"] = try measure(count: 100, hits: 100) {
            try ConfigStore.mutate(in: directory) { $0.enabled = true }.enabled
        }
        results["toggle"] = try measure(count: 100, hits: 50) {
            try ConfigStore.mutate(in: directory) { $0.enabled.toggle() }.enabled
        }
        let restored = try ConfigStore.loadChecked(from: directory)
        precondition(restored == config)
        results["missing"] = try measure(count: 1_000, hits: 1_000) {
            try ConfigStore.loadChecked(from: missing) == .empty
        }
        results["absentGUI"] = try measure(count: 1_000, hits: 0) { try InstanceLock.isHeld(at: lock) }
        let owner = InstanceLock()
        let acquired = try owner.acquire(at: lock)
        precondition(acquired)
        results["heldGUI"] = try withExtendedLifetime(owner) {
            try measure(count: 1_000, hits: 1_000) { try InstanceLock.isHeld(at: lock) }
        }
        let report = try JSONSerialization.data(withJSONObject: results, options: [.prettyPrinted, .sortedKeys])
        FileHandle.standardOutput.write(report)
        print()
    }
}
