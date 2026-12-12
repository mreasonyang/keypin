import AppKit
import SwiftUI

enum PanelMetrics {
    static let popoverWidth: CGFloat = 352
    static let windowWidth: CGFloat = 388
    static let padding: CGFloat = 14
    static let titleHeight: CGFloat = 38
    static let footerHeight: CGFloat = 40
    static let setupFooterHeight: CGFloat = 62
    static let settingInset: CGFloat = 41
    static let rowHeight: CGFloat = 40
    static let rowSpacing: CGFloat = 2
    static let listFade: CGFloat = 13
    static let visibleRows = 6
    static let viewport = CGFloat(visibleRows) * (rowHeight + rowSpacing) + rowHeight / 2
}

extension Color {
    static func rgb(_ value: UInt32) -> Color {
        Color(.sRGB, red: Double(value >> 16 & 255) / 255, green: Double(value >> 8 & 255) / 255,
              blue: Double(value & 255) / 255)
    }
}

/// Gold marks the pin, not every interactive control. System colors remain
/// responsible for keyboard focus, links, and text selection.
enum PanelInk {
    static let gold = Color.rgb(0xFFC458)
    static let onGold = Color.rgb(0x41290A)
    static func canvas(_ scheme: ColorScheme) -> Color { .rgb(scheme == .dark ? 0x1C1D20 : 0xF4F5F7) }
    static func group(_ scheme: ColorScheme) -> Color { scheme == .dark ? .rgb(0x2B2D31) : .white }
    static func selection(_ scheme: ColorScheme) -> Color { .rgb(scheme == .dark ? 0x473B2B : 0xFFF1D6) }

    static func match(_ scheme: ColorScheme) -> (ink: Color, background: Color) {
        scheme == .dark ? (.rgb(0xFFE8B7), .rgb(0x674D23)) : (onGold, .rgb(0xFFE3A3))
    }

    static func secondary(_ scheme: ColorScheme, _ contrast: ColorSchemeContrast) -> Color {
        if contrast == .increased { return .primary }
        return .rgb(scheme == .dark ? 0xB9C0CB : 0x545C69)
    }
}

/// Pair the physical key, caption and surface with the same state. The icon
/// and the localized status are always present, independent of color vision.
enum PinTone: CaseIterable {
    case active, paused, waiting, attention

    init(_ state: RuntimeState) {
        switch state {
        case .keeping, .setup: self = .active
        case .paused, .stopped: self = .paused
        case .waiting, .switching, .secureInput: self = .waiting
        case .missingSource, .error, .conflictPaused: self = .attention
        }
    }

    var key: KeyFinish {
        switch self {
        case .active: return .gold
        case .paused: return .ivory
        case .waiting: return .frost
        case .attention: return .peach
        }
    }

    func palette(_ scheme: ColorScheme) -> (start: Color, end: Color, ink: Color) {
        switch (self, scheme == .dark) {
        case (.active, false): return (.rgb(0xFFEAC0), .rgb(0xFFF9EF), .rgb(0x78511B))
        case (.active, true): return (.rgb(0x4C3B25), .rgb(0x312D29), .rgb(0xFFD58A))
        case (.paused, false): return (.rgb(0xEAEDF2), .white, .rgb(0x525C69))
        case (.paused, true): return (.rgb(0x383C44), .rgb(0x2B2D31), .rgb(0xC8CED8))
        case (.waiting, false): return (.rgb(0xDDEEFF), .rgb(0xF6FAFF), .rgb(0x365B7E))
        case (.waiting, true): return (.rgb(0x293F56), .rgb(0x282F39), .rgb(0xB4D9FF))
        case (.attention, false): return (.rgb(0xFFE4D5), .rgb(0xFFF8F4), .rgb(0x8E4126))
        case (.attention, true): return (.rgb(0x503328), .rgb(0x332E2D), .rgb(0xFFC2AA))
        }
    }
}

/// Limit the influence of the desktop behind the window on the list and
/// secondary labels. Reduce Transparency takes a fully opaque path.
struct PanelBackground: View {
    let inWindow: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduced
    @Environment(\.previewReduceTransparency) private var previewReduced
    @Environment(\.panelContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let solid = reduced || previewReduced || contrast == .increased
        ZStack {
            if inWindow && !solid { WindowMaterial() }
            PanelInk.canvas(scheme).opacity(solid ? 1 : 0.85)
        }
    }
}

struct KeyboardDeck: View {
    let tone: PinTone
    var hovered = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.panelContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
        let paint = tone.palette(scheme)
        shape.fill(LinearGradient(colors: [paint.start, paint.end], startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(shape.strokeBorder(paint.ink.opacity(contrast == .increased ? 0.75 : (hovered ? 0.42 : 0.2)),
                                        lineWidth: hovered && contrast == .increased ? 2 : 1))
            .shadow(color: .black.opacity(0.045), radius: 1.5, y: 1)
    }
}

private struct GroupSurface: ViewModifier {
    @Environment(\.panelContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        content
            .background {
                shape.fill(PanelInk.group(scheme))
                    .shadow(color: Color.black.opacity(scheme == .dark ? 0.1 : 0.045), radius: 1.5, y: 1)
            }
            .overlay {
                shape.strokeBorder(Color.primary.opacity(contrast == .increased ? 0.44 : 0.085), lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}

/// Hint at more content only on the edges that actually overflow. A selected
/// first or last row stays crisp once it reaches its end of the scroll range.
struct PanelScroll<Content: View>: View {
    let height: CGFloat
    var inGroup = false
    @ViewBuilder var content: Content
    @Namespace private var viewport
    @State private var overflow: Edge.Set = []
    @Environment(\.colorScheme) private var scheme
    @Environment(\.panelContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduced
    @Environment(\.previewReduceTransparency) private var previewReduced

    var body: some View {
        let space = viewport
        let limit = height
        ScrollView {
            content.onGeometryChange(for: Edge.Set.self) { proxy in
                let frame = proxy.frame(in: .named(space))
                var edges: Edge.Set = []
                if frame.minY < -1 { edges.insert(.top) }
                if frame.maxY > limit + 1 { edges.insert(.bottom) }
                return edges
            } action: { overflow = $0 }
        }
        .frame(height: height)
        .coordinateSpace(name: space)
        .overlay(alignment: .top) { fade(.top) }
        .overlay(alignment: .bottom) { fade(.bottom) }
    }

    @ViewBuilder private func fade(_ edge: Edge.Set) -> some View {
        if overflow.contains(edge), !reduced, !previewReduced, contrast != .increased {
            let surface = inGroup ? PanelInk.group(scheme) : PanelInk.canvas(scheme)
            LinearGradient(colors: [surface, surface.opacity(0)],
                           startPoint: edge == .top ? .top : .bottom,
                           endPoint: edge == .top ? .bottom : .top)
                .frame(height: inGroup ? PanelMetrics.listFade : 11)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

struct ShortcutKey: View {
    let text: String
    @Environment(\.colorScheme) private var scheme
    @Environment(\.panelContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        Text(text).font(.system(size: 11, weight: .medium, design: .rounded))
            .monospacedDigit().fixedSize()
            .padding(.horizontal, 5)
            .frame(minWidth: 20, minHeight: 19)
            .foregroundStyle(PanelInk.secondary(scheme, contrast))
            .background(shape.fill(Color.primary.opacity(0.035)))
            .overlay(shape.strokeBorder(Color.primary.opacity(contrast == .increased ? 0.55 : 0.15)))
    }
}

extension View {
    func groupSurface() -> some View { modifier(GroupSurface()) }

    func secondaryLabel() -> some View { modifier(SecondaryLabel()) }

}

private struct SecondaryLabel: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.panelContrast) private var contrast

    func body(content: Content) -> some View {
        content.font(.system(size: 12))
            .foregroundStyle(PanelInk.secondary(scheme, contrast))
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct PanelActionStyle: ViewModifier {
    var prominent = false
    @Environment(\.previewLegacyAppearance) private var legacy
    @Environment(\.accessibilityReduceTransparency) private var reduced
    @Environment(\.previewReduceTransparency) private var previewReduced
    @Environment(\.panelContrast) private var contrast

    @ViewBuilder func body(content: Content) -> some View {
        if prominent {
            content.buttonStyle(PrimaryActionStyle())
        } else if #available(macOS 26.0, *), !legacy && !reduced && !previewReduced && contrast != .increased {
            content.buttonStyle(.glassProminent).tint(Color.rgb(0x536275))
        } else {
            content.buttonStyle(.bordered)
        }
    }
}

/// Keep the label and fill together even when the panel loses key-window
/// status. Native swatches can dim independently of the text on macOS.
private struct PrimaryActionStyle: ButtonStyle {
    @Environment(\.controlSize) private var size
    @Environment(\.isEnabled) private var enabled
    @Environment(\.panelContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let large = size == .large
        let shape = RoundedRectangle(cornerRadius: large ? 11 : 8, style: .continuous)
        let neutral = Color.rgb(scheme == .dark ? 0x434750 : 0xE0E3E9)
        let foreground = enabled ? PanelInk.onGold : PanelInk.secondary(scheme, contrast)
        let fill = enabled ? PanelInk.gold : neutral

        configuration.label
            .font(.system(size: large ? 13 : 12, weight: .semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, large ? 15 : 10)
            .frame(minHeight: large ? 34 : 26)
            .background {
                shape.fill(fill.gradient)
                    .shadow(color: .black.opacity(enabled ? 0.10 : 0), radius: 1, y: 1)
            }
            .overlay {
                shape.fill(configuration.isPressed ? .black.opacity(0.12) : .white.opacity(enabled && hovered ? 0.12 : 0))
                    .overlay(shape.strokeBorder(foreground.opacity(contrast == .increased ? 0.64 : 0.18)))
                    .allowsHitTesting(false)
            }
            .contentShape(shape)
            .onHover { hovered = $0 }
    }
}

/// Use the same hit area, pressed feedback and disabled contrast for text and row actions.
struct PanelButtonStyle: ButtonStyle {
    enum Kind { case action, row, inline }
    let kind: Kind

    init(_ kind: Kind = .action) { self.kind = kind }

    func makeBody(configuration: Configuration) -> some View {
        HoverBody(configuration: configuration, kind: kind)
    }

    private struct HoverBody: View {
        let configuration: Configuration
        let kind: Kind
        @State private var hovered = false
        @Environment(\.colorScheme) private var scheme
        @Environment(\.isEnabled) private var enabled
        @Environment(\.panelContrast) private var contrast

        var body: some View {
            let highlight = enabled && (hovered || configuration.isPressed)
            let row = kind == .row
            let inline = kind == .inline
            let highlightOpacity = configuration.isPressed || contrast == .increased ? 0.16 : 0.09
            let shape = RoundedRectangle(cornerRadius: inline ? 7 : 9, style: .continuous)
            configuration.label
                .environment(\.keyPressed, configuration.isPressed)
                .environment(\.keyHovered, highlight)
                .font(row ? .body : .system(size: 12, weight: inline ? .semibold : .medium))
                .foregroundStyle(row || inline || highlight ? Color.primary : PanelInk.secondary(scheme, contrast))
                .padding(.horizontal, row ? 0 : (inline ? 9 : 7))
                .frame(minWidth: 28, minHeight: inline ? 25 : 28)
                .background {
                    shape.fill(Color.primary.opacity(highlight ? highlightOpacity : (inline ? 0.05 : 0)))
                    if inline {
                        shape.strokeBorder(Color.primary.opacity(contrast == .increased ? 0.46 : 0.12))
                    }
                }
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

// MARK: - Grouped preferences

/// The same operation always gets the same icon in setup and preferences.
enum SettingIcon: String {
    case login = "power"
    case language = "globe"
    case keyboard = "keyboard"
    case pin = "pin.fill"
    case setup = "wand.and.stars"
    case help = "questionmark"
    case privacy = "hand.raised.fill"
    case logs = "folder.fill"
    case update = "arrow.down.circle"
    case check = "arrow.clockwise"
    case download = "square.and.arrow.down"
    case warning = "exclamationmark.triangle.fill"
    case about

    private var tint: Color {
        switch self {
        case .login, .privacy: return .rgb(0x23786C)
        case .language, .logs, .update: return .rgb(0x3C699C)
        case .setup, .pin: return PanelInk.gold
        case .warning: return .rgb(0xB14E2B)
        default: return .rgb(0x545F70)
        }
    }

    @ViewBuilder var image: some View {
        if self == .about {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable().interpolation(.high).frame(width: 22, height: 22)
        } else {
            Image(systemName: rawValue)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(self == .pin || self == .setup ? PanelInk.onGold : .white)
                .frame(width: 22, height: 22)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(tint.gradient))
        }
    }
}

struct SettingsGroup<Content: View>: View {
    var title: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let title {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .secondaryLabel()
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
    let icon: SettingIcon
    let title: String
    var caption: String? = nil
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            icon.image.accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.system(size: 13, weight: .medium))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    trailing.fixedSize()
                }
                .frame(minHeight: 22)
                if let caption {
                    Text(caption).secondaryLabel()
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }
}

struct InsetDivider: View {
    var body: some View { Divider().padding(.leading, PanelMetrics.settingInset).padding(.trailing, 9) }
}

/// Keep the native switch as the only VoiceOver and keyboard target. The
/// visible label also accepts pointer clicks without wrapping a control in a
/// second button or intercepting clicks and drags on the switch itself.
struct SettingSwitch: View {
    let icon: SettingIcon
    let title: String
    let id: String
    var caption: String? = nil
    @Binding var isOn: Bool
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                HStack(spacing: 10) {
                    icon.image
                    Text(title)
                        .font(.system(size: 13, weight: .medium))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
                .onTapGesture { if enabled { isOn.toggle() } }
                .accessibilityHidden(true)
                Toggle(title, isOn: $isOn)
                    .labelsHidden().toggleStyle(.switch).controlSize(.small).fixedSize()
                    .accessibilityLabel(title)
                    .accessibilityHint(caption ?? "")
                    .accessibilityIdentifier(id)
            }
            .onHover { hovered = $0 }
            if let caption {
                Text(caption).secondaryLabel()
                    .padding(.leading, PanelMetrics.settingInset - 9)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
            .fill(Color.primary.opacity(hovered && enabled ? 0.055 : 0)))
    }
}

/// Surface individual failures with their own retry action. A verbose system
/// error can be expanded and copied without taking over the whole picker.
struct NoticeView: View {
    let notice: PanelNotice
    @Binding var expanded: Set<PanelNotice.Kind>
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    var revealFile: (() -> Void)? = nil
    @Environment(\.colorScheme) private var scheme
    @Environment(\.panelContrast) private var contrast

    private var long: Bool { notice.message.count > 100 || notice.message.contains("\n") }
    private var isExpanded: Bool { expanded.contains(notice.id) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let secure = notice.id == .secureInput
        let tint = secure ? Color.rgb(scheme == .dark ? 0xA8D9FF : 0x27577E)
                          : Color.rgb(scheme == .dark ? 0xFFB996 : 0x963E1D)
        let background = secure ? Color.rgb(scheme == .dark ? 0x233548 : 0xE6F3FF)
                                : Color.rgb(scheme == .dark ? 0x412E29 : 0xFFF1EA)
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: secure ? "lock.shield.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 22, height: 17)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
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
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .background(shape.fill(background))
        .overlay(shape.strokeBorder(tint.opacity(contrast == .increased ? 0.75 : 0.2)).allowsHitTesting(false))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("notice-\(notice.id)")
    }

    @ViewBuilder private var actions: some View {
        if long || action != nil || revealFile != nil {
            HStack(spacing: 6) {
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
            .buttonStyle(PanelButtonStyle(.inline))
            .padding(.top, 3)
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
private struct PreviewIncreaseContrast: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    // An AppKit high-contrast appearance alone doesn't change SwiftUI's
    // accessibility environment. Keep the system preference in normal use.
    var panelContrast: ColorSchemeContrast { previewIncreaseContrast ? .increased : colorSchemeContrast }
    var previewIncreaseContrast: Bool {
        get { self[PreviewIncreaseContrast.self] }
        set { self[PreviewIncreaseContrast.self] = newValue }
    }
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
            .focusable(false)
            .frame(width: 0, height: 0)
            .opacity(0)
            .accessibilityHidden(true)
    }
}
