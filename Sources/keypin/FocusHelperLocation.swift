import Foundation

/// A different bundle identity keeps Sparkle's host-process lookup unambiguous.
/// The helper must never fall back to the GUI executable, even for local builds.
enum FocusHelperLocation {
    static let bundleIdentifier = FocusHelperInvocation.bundleIdentifier
    static let bundlePath = "Contents/Helpers/KeyPin Focus Helper.app"
    static let executableName = "keypin-focus"

    enum Failure: Error, Equatable, LocalizedError {
        case applicationRequired
        case helperUnavailable

        var errorDescription: String? {
            switch self {
            case .applicationRequired: L10n.text("enf.helper-app-required")
            case .helperUnavailable: L10n.text("enf.helper-unavailable")
            }
        }
    }

    static func executable(in application: Bundle, fileManager: FileManager = .default) throws -> URL {
        guard application.bundleURL.pathExtension == "app", application.bundleIdentifier == "app.keypin" else {
            throw Failure.applicationRequired
        }
        let helperURL = application.bundleURL.resolvingSymlinksInPath().appendingPathComponent(bundlePath, isDirectory: true)
        let expected = helperURL.appendingPathComponent("Contents/MacOS/\(executableName)")
        guard let helper = Bundle(url: helperURL), helper.bundleIdentifier == bundleIdentifier,
              helper.executableURL?.standardizedFileURL == expected.standardizedFileURL,
              expected.resolvingSymlinksInPath() == expected.standardizedFileURL,
              fileManager.isExecutableFile(atPath: expected.path) else {
            throw Failure.helperUnavailable
        }
        return expected
    }
}
