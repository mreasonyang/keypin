import Foundation

/// Run each workload in its own process. Only the panel benchmark needs an
/// AppKit application and localized resources. None starts a KeyPin service.
@main
@MainActor
enum BenchmarkMain {
    static func main() throws {
        switch CommandLine.arguments.dropFirst().first {
        case "panel": try PanelBench.run()
        case "storage": try StorageBench.run()
        case "diagnostics": try DiagnosticBench.run()
        default: exit(EX_USAGE)
        }
    }
}
