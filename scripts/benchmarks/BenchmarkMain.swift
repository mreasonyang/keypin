import Foundation

/// Run each workload in its own process. The UI benchmarks use AppKit and
/// localized resources. None of the workloads starts a KeyPin service.
@main
@MainActor
enum BenchmarkMain {
    static func main() throws {
        switch CommandLine.arguments.dropFirst().first {
        case "panel": try PanelBench.run()
        case "interaction": InteractionBench.run()
        case "window2": InteractionBench.run(windowCount: 2)
        case "window200": InteractionBench.run(windowCount: 200)
        case "storage": try StorageBench.run()
        case "diagnostics": try DiagnosticBench.run()
        default: exit(EX_USAGE)
        }
    }
}
