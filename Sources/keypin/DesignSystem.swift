import AppKit
import SwiftUI

enum PanelMetrics {
    static let popoverWidth: CGFloat = 352
    static let windowWidth: CGFloat = 388
    static let padding: CGFloat = 14
    static let titleHeight: CGFloat = 38
    static let footerHeight: CGFloat = 42
    static let setupFooterHeight: CGFloat = 62
    static let rowHeight: CGFloat = 40
    static let rowSpacing: CGFloat = 2
    static let visibleRows = 6
    static let viewport = CGFloat(visibleRows) * (rowHeight + rowSpacing) + rowHeight / 2
}

// MARK: - Materials and controls

/// Content sits on standard, legible surfaces. Glass is reserved for actions.
private struct GroupSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduced
    @Environment(\.previewReduceTransparency) private var previewReduced
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        let solid = reduced || previewReduced || contrast == .increased
        content
            .background {
                if solid {
                    shape.fill(Color(nsColor: .controlBackgroundColor))
                } else {
                    shape.fill(Color.white.opacity(scheme == .dark ? 0.075 : 0.66))
                }
            }
            .overlay {
                shape.strokeBorder(Color.primary.opacity(contrast == .increased ? 0.42 : 0.09), lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}

extension View {
    func groupSurface() -> some View { modifier(GroupSurface()) }

    func panelSwitch() -> some View {
        labelsHidden().toggleStyle(.switch).controlSize(.small).fixedSize()
    }
}

struct PanelActionStyle: ViewModifier {
    var prominent = false
    @Environment(\.previewLegacyAppearance) private var legacy
    @Environment(\.accessibilityReduceTransparency) private var reduced
    @Environment(\.previewReduceTransparency) private var previewReduced
    @Environment(\.colorSchemeContrast) private var contrast

    @ViewBuilder func body(content: Content) -> some View {
        if !prominent {
            content.buttonStyle(.bordered)
        } else if #available(macOS 26.0, *), !legacy && !reduced && !previewReduced && contrast != .increased {
            content.buttonStyle(.glassProminent)
        } else {
            content.buttonStyle(.borderedProminent)
        }
    }
}

/// Use the same hit area, pressed feedback and disabled contrast for text and row actions.
struct PanelButtonStyle: ButtonStyle {
    var isRow = false

    func makeBody(configuration: Configuration) -> some View {
        HoverBody(configuration: configuration, isRow: isRow)
    }

    private struct HoverBody: View {
        let configuration: Configuration
        let isRow: Bool
        @State private var hovered = false
        @Environment(\.isEnabled) private var enabled
        @Environment(\.colorSchemeContrast) private var contrast

        var body: some View {
            let highlight = enabled && (hovered || configuration.isPressed)
            let opacity = configuration.isPressed || contrast == .increased ? 0.15 : 0.075
            configuration.label
                .font(isRow ? .body : .system(size: 12, weight: .medium))
                .foregroundStyle(isRow || highlight || contrast == .increased ? Color.primary : .secondary)
                .padding(.horizontal, isRow ? 0 : 7)
                .frame(minWidth: 28, minHeight: 28)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.primary.opacity(highlight ? opacity : 0)))
                .contentShape(Rectangle())
                .opacity(enabled ? 1 : 0.5)
                .onHover { hovered = $0 }
        }
    }
}

struct ToolbarButton: View {
    let symbol: String
    let title: String
    let id: String
    var shortcutHint: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium))
        }
        .buttonStyle(PanelButtonStyle())
        .help(shortcutHint.map { title + "  " + $0 } ?? title)
        .accessibilityLabel(title)
        .accessibilityIdentifier(id)
    }
}

// MARK: - KeyPin and source artwork

/// Echo the raised middle key of the app icon. The symbol and text carry
/// the state even with color differentiation or increased contrast enabled.
struct PinKey: View {
    var symbol = "pin.fill"
    var active = true
    var size: CGFloat = 38
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let dark = scheme == .dark
        let lip = active ? Color(red: 0.75, green: 0.47, blue: 0.13) : Color(white: dark ? 0.23 : 0.71)
        let top = active ? Color(red: 1, green: 0.88, blue: 0.59) : Color(white: dark ? 0.43 : 1)
        let bottom = active ? Color(red: 0.99, green: 0.73, blue: 0.28) : Color(white: dark ? 0.31 : 0.89)
        let ink = active ? Color(red: 0.30, green: 0.17, blue: 0.025) : Color.primary
        let outline = RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
        ZStack {
            outline.fill(lip)
                .shadow(color: .black.opacity(0.1), radius: 2, y: 2)
            outline.fill(LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom))
                .overlay(outline.strokeBorder(.white.opacity(active ? 0.55 : 0.18), lineWidth: 1))
                .overlay {
                    Image(systemName: symbol)
                        .font(.system(size: size * 0.43, weight: .semibold))
                        .foregroundStyle(ink)
                }
                .padding(.horizontal, 1)
                .padding(.bottom, size * 0.09)
            outline.strokeBorder(Color.primary.opacity(contrast == .increased ? 0.62 : 0.14), lineWidth: 1)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Native input-method artwork keeps its colors and aspect ratio. When macOS
/// supplies no icon, a key bearing the source's initial distinguishes the rows.
struct SourceArtwork: View {
    let image: NSImage
    let name: String
    var size: CGFloat = 24

    var body: some View {
        Group {
            if image === MenuBarIcon.image, let initial = name.first(where: { $0.isLetter || $0.isNumber }) {
                Text(String(initial).uppercased())
                    .font(.system(size: size * 0.51, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: size * 0.90, height: size * 0.84)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.primary.opacity(0.045)))
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(Color.secondary.opacity(0.65), lineWidth: 1))
            } else {
                Image(nsImage: image)
                    .renderingMode(image.isTemplate ? .template : .original)
                    .resizable().scaledToFit()
                    .frame(width: size * 22 / 24, height: size * 18 / 24)
            }
        }
        .foregroundStyle(.primary)
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - Grouped preferences

struct SettingsGroup<Content: View>: View {
    var title: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let title {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(spacing: 0) { content }
                .padding(4)
                .groupSurface()
        }
    }
}

struct SettingRow<Trailing: View>: View {
    let symbol: String
    let title: String
    var caption: String? = nil
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.body)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    trailing.fixedSize()
                }
                .frame(minHeight: 22)
                if let caption {
                    Text(caption)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }
}

struct InsetDivider: View {
    var body: some View { Divider().padding(.leading, 39).padding(.trailing, 9) }
}

/// Surface individual failures with their own retry action. A verbose system
/// error can be expanded and copied without taking over the whole picker.
struct NoticeView: View {
    let notice: PanelNotice
    @Binding var expanded: Set<PanelNotice.Kind>
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    var revealFile: (() -> Void)? = nil

    private var long: Bool { notice.message.count > 100 || notice.message.contains("\n") }
    private var isExpanded: Bool { expanded.contains(notice.id) }

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                // Keep retry and collapse visible even for a multi-screen error.
                if isExpanded { actions }
                Text(notice.message)
                    .font(.system(size: 12))
                    .lineLimit(long && !isExpanded ? 2 : nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if !isExpanded { actions }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(11)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.orange.opacity(0.11)))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.orange.opacity(0.25)))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("notice-\(notice.id)")
    }

    @ViewBuilder private var actions: some View {
        if long || action != nil || revealFile != nil {
            HStack(spacing: 14) {
                if let actionTitle, let action {
                    Button(actionTitle, action: action)
                        .accessibilityIdentifier("notice-action-\(notice.id)")
                }
                if let revealFile {
                    Button(L10n.text("ui.show-in-finder"), action: revealFile)
                        .accessibilityIdentifier("configuration-reveal")
                }
                if long {
                    Button(L10n.text(isExpanded ? "ui.less" : "ui.details")) {
                        if isExpanded { expanded.remove(notice.id) }
                        else { expanded.insert(notice.id) }
                    }
                    .accessibilityIdentifier("notice-details-\(notice.id)")
                }
            }
            .buttonStyle(.link)
            .font(.system(size: 12, weight: .medium))
        }
    }
}

// MARK: - Window background

/// Observe the actual hosting screen, including a popover opened on another display.
/// Updating a size value preserves the panel's navigation and search state.
struct PanelScreenHeight: NSViewRepresentable {
    var onChange: (CGFloat) -> Void

    func makeNSView(context: Context) -> ScreenView {
        let view = ScreenView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: ScreenView, context: Context) { view.onChange = onChange }

    final class ScreenView: NSView {
        var onChange: ((CGFloat) -> Void)?
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeObservers()
            guard let window else { return }
            let center = NotificationCenter.default
            observers.append(center.addObserver(forName: NSWindow.didChangeScreenNotification, object: window, queue: .main) { [weak self] _ in
                self?.publishHeight()
            })
            observers.append(center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                self?.publishHeight()
            })
            publishHeight()
        }

        private func publishHeight() {
            guard let screen = window?.screen else { return }
            let height = max(120, screen.visibleFrame.height - 40)
            // Hosting attachment can occur during a SwiftUI update; publish on the next main turn.
            DispatchQueue.main.async { [weak self, weak screen] in
                guard let self, let screen, self.window?.screen === screen else { return }
                self.onChange?(height)
            }
        }

        private func removeObservers() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers.removeAll()
        }

        deinit { removeObservers() }
    }
}

struct WindowMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .underWindowBackground
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// Debug previews can force the reduced-transparency path without changing system settings.
private struct PreviewReduceTransparency: EnvironmentKey { static let defaultValue = false }
private struct PreviewLegacyAppearance: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var previewLegacyAppearance: Bool {
        get { self[PreviewLegacyAppearance.self] }
        set { self[PreviewLegacyAppearance.self] = newValue }
    }
    var previewReduceTransparency: Bool {
        get { self[PreviewReduceTransparency.self] }
        set { self[PreviewReduceTransparency.self] = newValue }
    }
}

/// Opens Keyboard settings; previews never leave the sandboxed demo.
func openKeyboardSettings(isPreview: Bool) {
    guard !isPreview, let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") else { return }
    NSWorkspace.shared.open(url)
}

/// Keyboard shortcuts for an accessory app, which has no main menu to provide them.
struct HiddenShortcut: View {
    let key: KeyEquivalent
    var modifiers: EventModifiers = .command
    let action: () -> Void
    var body: some View {
        Button("", action: action)
            .keyboardShortcut(key, modifiers: modifiers)
            .frame(width: 0, height: 0)
            .opacity(0)
            .accessibilityHidden(true)
    }
}
