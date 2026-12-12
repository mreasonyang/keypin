import Darwin

#if KEYPIN_PREVIEW
// A preview has no live input-source operations, even when its nested
// executable is invoked directly.
@main
enum PreviewFocusMain {
    static func main() { exit(EX_USAGE) }
}
#else
import AppKit
import Carbon
import Foundation

/// The nested executable has one job. It never links the GUI, CLI, updater
/// or diagnostics and uses the same request validation as the application.
@main
@MainActor
enum FocusMain {
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard case .focus(let sourceID) = FocusHelperInvocation.resolve(
            bundleIdentifier: Bundle.main.bundleIdentifier, arguments: arguments
        ) else { exit(EX_USAGE) }
        FocusHelper.run(id: sourceID, automatic: arguments.count == 3)
    }
}

extension FocusHelper {
    @MainActor static func run(id: String, automatic: Bool) -> Never {
        guard requestIsCurrent(id: id, automatic: automatic, config: ConfigStore.load()) else {
            exit(staleExit)
        }
        guard !IsSecureEventInputEnabled() else { exit(secureExit) }
        guard let target = Catalog.find(id) else { exit(missingExit) }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        guard let screen = NSScreen.main else { exit(switchExit) }
        guard requestIsCurrent(id: id, automatic: automatic, config: ConfigStore.load()) else {
            exit(staleExit)
        }
        guard canSelect(currentID: Catalog.current().id, automatic: automatic) else { exit(staleExit) }
        guard !IsSecureEventInputEnabled() else { exit(secureExit) }
        guard TISSelectInputSource(target.ref) == noErr else { exit(switchExit) }

        let side: CGFloat = 3
        let frame = screen.visibleFrame
        let window = NSWindow(
            contentRect: NSRect(x: frame.maxX - side - 8, y: frame.minY + 8, width: side, height: side),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .stationary]
        guard !IsSecureEventInputEnabled() else { exit(secureExit) }
        guard requestIsCurrent(id: id, automatic: automatic, config: ConfigStore.load()) else {
            exit(staleExit)
        }
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(150)) {
            guard requestIsCurrent(id: id, automatic: automatic, config: ConfigStore.load()) else {
                exit(staleExit)
            }
            exit(Catalog.current().id == id ? 0 : switchExit)
        }
        app.run()
        exit(switchExit)
    }
}
#endif
