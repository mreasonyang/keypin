import Foundation

enum FocusHelperInvocation: Equatable {
    static let bundleIdentifier = "app.keypin.focus-helper"

    case application
    case focus(sourceID: String)
    case reject

    /// Runs before configuration loading or AppKit initialization. Opening the
    /// nested bundle cannot start another GUI, CLI, updater, or preview process.
    static func resolve(bundleIdentifier: String?, arguments: [String]) -> Self {
        guard bundleIdentifier == Self.bundleIdentifier else {
            return arguments.first == "focus" ? .reject : .application
        }
        guard arguments.first == "focus", (2...3).contains(arguments.count), !arguments[1].isEmpty,
              arguments.count == 2 || arguments[2] == "--automatic" else { return .reject }
        return .focus(sourceID: arguments[1])
    }
}

/// CJK input methods still need the isolated focus workaround on affected macOS versions.
/// The helper validates its request again because configuration may change while it starts.
enum FocusHelper {
    static let secureExit: Int32 = 75
    static let staleExit: Int32 = 76
    static let missingExit: Int32 = 77
    static let switchExit: Int32 = 78

    static func requestIsCurrent(id: String, automatic: Bool, config: Config) -> Bool {
        config.sourceID == id && (!automatic || config.enabled)
    }

    /// TIS can lose the current keyboard during a session transition. A
    /// background request must wait for a fresh observation in that case.
    static func canSelect(currentID: String, automatic: Bool) -> Bool {
        !automatic || !currentID.isEmpty
    }
}
