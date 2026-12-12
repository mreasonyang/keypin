import Darwin
import Foundation

/// Synthetic service callbacks and a disposable log directory only. No application is launched.
struct DiagnosticBench {
    typealias Timing = (wall: Double, cpu: Double)

    // Keep process CPU separate from elapsed time, which includes competing build jobs and I/O.
    static func elapsed(_ body: () throws -> Void) rethrows -> Timing {
        let processor = clock()
        let start = DispatchTime.now().uptimeNanoseconds
        try body()
        return (Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000,
                Double(clock() - processor) * 1_000 / Double(CLOCKS_PER_SEC))
    }

    static func report(_ timings: [Timing], _ counts: [String: Any]) -> [String: Any] {
        let wall = timings.map { $0.wall }
        let cpu = timings.map { $0.cpu }
        return counts.merging(["samples": wall, "median": wall.sorted()[wall.count / 2],
                               "cpuSamples": cpu, "cpuMedian": cpu.sorted()[cpu.count / 2]]) { _, value in value }
    }

    static func run() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("KeyPin-Diagnostics-\(UUID().uuidString)")
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = DiagnosticSnapshot(state: .keeping, secureInput: false, keepingEnabled: true,
                                          targetAvailable: true, currentMatchesTarget: true, configurationError: false)
        var result: [String: Any] = ["unit": "milliseconds per batch"]
        var reads = 0
        var clocks = 0
        var events = 0
        let recorder = RuntimeDiagnostics(write: { _ in events += 1 }, uptime: { clocks += 1; return 100 },
            date: { now }, context: { preconditionFailure("Unexpected metadata collection") },
            includeApplicationMetadata: { reads += 1; return false })
        recorder.observe(snapshot)
        let polls = 250_000
        let quiet = (0..<7).map { _ -> Timing in
            reads = 0
            clocks = 0
            return elapsed { for _ in 0..<polls { recorder.observe(snapshot) } }
        }
        precondition(events == 2)
        result["unchanged"] = report(quiet, ["count": polls, "preferenceReads": reads,
                                             "clockReads": clocks, "totalEvents": events])

        let event = DiagnosticEvent(schemaVersion: 1, timestamp: now, sessionID: UUID(), processID: 42,
                                    event: .runtimeChanged, snapshot: snapshot, applicationMetadataEnabled: false)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var line = try encoder.encode(event)
        line.append(10)
        var data = Data()
        let rows = 512 * 1_024 / line.count
        for _ in 0..<rows { data.append(line) }
        let urls = ["diagnostics.jsonl", "diagnostics.1.jsonl", "diagnostics.2.jsonl"].map { root.appendingPathComponent($0) }
        for url in urls { try data.write(to: url) }

        let store = DiagnosticLogStore(directory: root, date: { now }, includeApplicationMetadata: { reads += 1; return false })
        let cold = try elapsed { _ = try store.prepareDirectory() }
        let reopen = try (0..<7).map { _ -> Timing in
            reads = 0
            return try elapsed { _ = try store.prepareDirectory() }
        }
        for url in urls {
            let retained = try Data(contentsOf: url)
            precondition(retained == data, "Unchanged records must be preserved")
        }
        result["prepare"] = report(reopen, ["rows": rows * urls.count, "bytes": data.count * urls.count,
                                            "cold": cold.wall, "coldCPU": cold.cpu, "preferenceReads": reads])

        // Flush every 32 events to stay under the 64-slot queue even on a slow disk.
        let batches = 20
        let writes = try (0..<5).map { index -> Timing in
            let writer = DiagnosticLogStore(directory: root.appendingPathComponent("writes-\(index)"), date: { now })
            let time = elapsed {
                for _ in 0..<batches {
                    for _ in 0..<32 { writer.append(event) }
                    writer.flush()
                }
            }
            let output = try Data(contentsOf: writer.directory.appendingPathComponent("diagnostics.jsonl"))
            precondition(output == data.prefix(line.count * batches * 32), "Log entries changed or dropped")
            return time
        }
        result["append"] = report(writes, ["count": batches * 32])
        let report = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
        FileHandle.standardOutput.write(report)
        print()
    }
}
