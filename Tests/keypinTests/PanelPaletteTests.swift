import AppKit
import SwiftUI
import XCTest
@testable import keypin

final class PanelPaletteTests: XCTestCase {
    private func luminance(_ color: Color) throws -> CGFloat {
        let rgb = try XCTUnwrap(NSColor(color).usingColorSpace(.sRGB))
        func linear(_ value: CGFloat) -> CGFloat {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
    }

    private func assertReadable(_ ink: Color, on surface: Color, line: UInt = #line) throws {
        let a = try luminance(ink)
        let b = try luminance(surface)
        XCTAssertGreaterThanOrEqual((max(a, b) + 0.05) / (min(a, b) + 0.05), 4.5, line: line)
    }

    func testSecondaryLabelsOnEveryStandardSurface() throws {
        for scheme in [ColorScheme.light, .dark] {
            let secondary = PanelInk.secondary(scheme, .standard)
            try assertReadable(secondary, on: PanelInk.group(scheme))
            try assertReadable(secondary, on: PanelInk.canvas(scheme))
            try assertReadable(secondary, on: PanelInk.selection(scheme))
            let match = PanelInk.match(scheme)
            try assertReadable(match.ink, on: match.background)
            for tone in PinTone.allCases {
                let colors = tone.palette(scheme)
                try assertReadable(colors.ink, on: colors.start)
                try assertReadable(colors.ink, on: colors.end)
            }
        }
    }

    func testPinLegendIsLegibleOnTheActionColor() throws {
        try assertReadable(PanelInk.onGold, on: PanelInk.gold)
    }
}
