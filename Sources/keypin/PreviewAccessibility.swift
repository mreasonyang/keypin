#if DEBUG
import AppKit

/// Read only this preview's hosted content. The accessibility client and
/// provider share a process, so the initial request must leave the main
/// thread free to service AppKit. No accessibility permission prompt.
enum PreviewAccessibility {
    static func prepare() {
        DispatchQueue.global(qos: .userInitiated).async {
            var windows: CFTypeRef?
            _ = AXUIElementCopyAttributeValue(AXUIElementCreateApplication(getpid()),
                                              kAXWindowsAttribute as CFString, &windows)
        }
    }

    private struct Element: Encodable {
        let id: String
        let role: String
        let label: String
        let value: String
        let enabled: Bool?
    }

    @MainActor
    static func report(_ view: NSView) {
        var elements: [Element] = []
        func visit(_ element: Any, depth: Int) {
            guard depth < 40, let item = element as? NSAccessibilityElementProtocol else { return }
            // SwiftUI nodes implement the optional AppKit selectors without
            // adopting the full NSAccessibilityProtocol used by NSControls.
            let node: AnyObject = item
            let id = item.accessibilityIdentifier?() ?? ""
            // Menu items can return attributed titles even on an API declared
            // as NSString. Normalize the two forms before bridging to Swift.
            func text(_ selector: Selector) -> String? {
                guard item.responds(to: selector), let object = item.perform(selector)?.takeUnretainedValue() else {
                    return nil
                }
                let result = (object as? NSAttributedString)?.string ?? object as? String
                return result?.isEmpty == false ? result : nil
            }
            if depth > 0 {
                let readValue: (() -> Any?)? = node.accessibilityValue
                let value = readValue?()
                elements.append(Element(id: id, role: node.accessibilityRole?()?.rawValue ?? "",
                                        label: text(#selector(NSAccessibilityProtocol.accessibilityLabel))
                                            ?? text(#selector(NSAccessibilityProtocol.accessibilityTitle)) ?? "",
                                        value: (value as? NSAttributedString)?.string
                                            ?? value as? String ?? (value as? NSNumber)?.stringValue ?? "",
                                        enabled: node.isAccessibilityEnabled?()))
            }
            for child in node.accessibilityChildren?() ?? [] { visit(child, depth: depth + 1) }
        }
        visit(view, depth: 0)
        guard !elements.isEmpty, let data = try? JSONEncoder().encode(elements) else { exit(7) }
        print("AX " + String(decoding: data, as: UTF8.self))
    }
}
#endif
