import AppKit

/// Source artwork in the menu bar; the app's keyboard remains the no-artwork fallback.
enum MenuBarIcon {
    static func inputSourceImage(_ source: NSImage?) -> NSImage {
        guard let source, source.size.width.isFinite, source.size.height.isFinite,
              source.size.width > 0, source.size.height > 0,
              let result = source.copy() as? NSImage else { return image }
        let scale = min(22 / source.size.width, 18 / source.size.height)
        result.size = NSSize(width: source.size.width * scale, height: source.size.height * scale)
        // A monochrome input-method PDF often arrives without a template flag.
        // Do not mask colored icons or black-on-white keyboard labels: their
        // opaque background is part of the artwork, and masking would erase it.
        result.isTemplate = source.isTemplate || hasSingleInkOnTransparency(source)
        return result
    }

    private static func hasSingleInkOnTransparency(_ source: NSImage) -> Bool {
        // Use a known, fixed-size RGBA buffer. AppKit's per-pixel colorAt
        // would allocate and convert up to 1,584 NSColors for a single glyph.
        let width = 44, height = 36
        let format = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: format), let bytes = bitmap.data else { return false }
        let rect = NSRect(x: 0, y: 0, width: width, height: height)
        bitmap.clear(rect)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: false)
        source.draw(in: rect, from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        let pixels = UnsafeRawBufferPointer(start: bytes, count: bitmap.bytesPerRow * height)
        var transparent = false
        var darkest: CGFloat = 1
        var lightest: CGFloat = 0
        var visible = false
        for y in 0..<height {
            let base = bitmap.bytesPerRow * y
            for x in 0..<width {
                let offset = base + x * 4
                let alpha = pixels[offset + 3]
                if alpha < 13 { transparent = true }
                guard alpha > 25 else { continue }
                // Un-premultiply so an antialiased edge has the same ink as
                // its opaque center. Skip pixels below ten percent opacity.
                let r = pixels[offset], g = pixels[offset + 1], b = pixels[offset + 2]
                let low = CGFloat(min(r, g, b)) / CGFloat(alpha)
                let high = CGFloat(max(r, g, b)) / CGFloat(alpha)
                guard high - low < 0.04 else { return false }
                darkest = min(darkest, low)
                lightest = max(lightest, high)
                if lightest - darkest > 0.12 { return false }
                visible = true
            }
        }
        return visible && transparent
    }

    static let image: NSImage = {
        let image = NSImage(size: NSSize(width: 22, height: 18), flipped: false) { _ in
            NSColor.white.setStroke()
            let deck = NSBezierPath(roundedRect: NSRect(x: 1, y: 4, width: 20, height: 10),
                                    xRadius: 2, yRadius: 2)
            deck.lineWidth = 1.3
            deck.stroke()

            NSColor.white.setFill()
            for index in 0..<3 {
                let raised = index == 1
                let key = NSRect(x: 3 + CGFloat(index) * 5.9, y: raised ? 6.7 : 6.4,
                                 width: 4.2, height: raised ? 5.1 : 4.8)
                NSBezierPath(roundedRect: key, xRadius: 0.9, yRadius: 0.9).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }()
}
