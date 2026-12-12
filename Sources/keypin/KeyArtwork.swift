import AppKit
import SwiftUI

enum KeyFinish { case graphite, ivory, gold, frost, peach }

private struct KeyPress: EnvironmentKey { static let defaultValue = false }
private struct KeyHover: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var keyHovered: Bool {
        get { self[KeyHover.self] }
        set { self[KeyHover.self] = newValue }
    }

    var keyPressed: Bool {
        get { self[KeyPress.self] }
        set { self[KeyPress.self] = newValue }
    }
}

/// A key has a separate rim and face. The rim stays put as the face travels
/// down, so pressing a key doesn't shift its row or change the hit target.
struct Keycap<Legend: View>: View {
    var finish: KeyFinish
    var size: CGFloat
    @ViewBuilder var legend: Legend
    @Environment(\.keyPressed) private var pressed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.panelContrast) private var contrast

    private struct Material {
        let top, bottom, rim, ink: Color
    }

    private var material: Material {
        switch finish {
        case .gold:
            return Material(top: .rgb(0xFFE1A0), bottom: .rgb(0xFFBB41), rim: .rgb(0xBD7114), ink: PanelInk.onGold)
        case .graphite:
            return Material(top: .rgb(0x616875), bottom: .rgb(0x464C56), rim: .rgb(0x242933), ink: .white)
        case .ivory:
            return Material(top: .white, bottom: .rgb(0xEBEEF2), rim: .rgb(0xB8BFC9), ink: .rgb(0x343C48))
        case .frost:
            return Material(top: .rgb(0xD5ECFF), bottom: .rgb(0x90C2EE), rim: .rgb(0x4B80AB), ink: .rgb(0x173953))
        case .peach:
            return Material(top: .rgb(0xFFD6C4), bottom: .rgb(0xFF9B75), rim: .rgb(0xAE5233), ink: .rgb(0x53210F))
        }
    }

    var body: some View {
        let body = RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
        let face = RoundedRectangle(cornerRadius: size * 0.21, style: .continuous)
        let paint = material
        let depth = max(2, (size * 0.1).rounded())
        let shadow = finish == .graphite ? 0.32 : 0.13
        ZStack {
            body.fill(paint.rim)
                .shadow(color: .black.opacity(shadow), radius: size * 0.045, y: size * 0.035)
            body.fill(LinearGradient(colors: [paint.top, paint.bottom, paint.rim],
                                     startPoint: .top, endPoint: .bottom))
                .padding(.bottom, 1)
            face.fill(LinearGradient(colors: [paint.top, paint.bottom], startPoint: .top, endPoint: .bottom))
                .overlay {
                    face.strokeBorder(LinearGradient(colors: [.white.opacity(finish == .graphite ? 0.26 : 0.86),
                                                               .white.opacity(0.08)], startPoint: .top, endPoint: .bottom),
                                      lineWidth: 1)
                }
                .overlay { legend.foregroundStyle(paint.ink) }
                .padding(.horizontal, max(1, size * 0.046))
                .padding(.top, 1)
                .padding(.bottom, depth)
                .offset(y: pressed && !reduceMotion ? depth - 1 : 0)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.09), value: pressed)
            body.strokeBorder(paint.ink.opacity(contrast == .increased ? 0.65 : 0.23), lineWidth: 1)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct PinKey: View {
    var state: RuntimeState = .keeping
    var size: CGFloat = 40

    var body: some View {
        Keycap(finish: PinTone(state).key, size: size) {
            Image(systemName: state == .paused ? "pin.slash" : state.symbol)
                .font(.system(size: size * 0.44, weight: .semibold))
                .rotationEffect(.degrees(state == .keeping ? 30 : 0))
        }
    }
}

struct LetterKey: View {
    let letter: String
    let size: CGFloat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Keycap(finish: scheme == .dark ? .graphite : .ivory, size: size) {
            Text(letter)
                .font(.system(size: size * 0.48, weight: .semibold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.65)
        }
    }
}

/// Retain each input method's own artwork. Sources without an icon get a
/// legible key legend instead of multiple identical KeyPin icons.
struct SourceArtwork: View {
    let image: NSImage
    let name: String
    var size: CGFloat = 24
    @Environment(\.colorScheme) private var scheme

    nonisolated static func legend(for name: String) -> String? {
        guard let start = name.firstIndex(where: { $0.isLetter || $0.isNumber }) else { return nil }
        // Numbered layouts should remain distinguishable at a glance.
        if name[start].isNumber { return String(name[start...].prefix(3).prefix(while: \.isNumber)) }
        return String(name[start]).uppercased()
    }

    var body: some View {
        Group {
            if image === MenuBarIcon.image, let text = Self.legend(for: name) {
                LetterKey(letter: text, size: size)
            } else {
                Keycap(finish: scheme == .dark ? .graphite : .ivory, size: size) {
                    Image(nsImage: image)
                        .renderingMode(image.isTemplate ? .template : .original)
                        .resizable().interpolation(.high).scaledToFit()
                        .frame(width: size * 0.75, height: size * 0.66)
                }
            }
        }
        .foregroundStyle(.primary)
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
