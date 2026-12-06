import AppKit

nonisolated enum HighlightColor: String, CaseIterable, Identifiable, Sendable {
    case yellow
    case green
    case pink
    case blue

    var id: String { rawValue }

    var components: (red: CGFloat, green: CGFloat, blue: CGFloat) {
        switch self {
        case .yellow: (1.0, 0.86, 0.32)
        case .green: (0.58, 0.87, 0.48)
        case .pink: (1.0, 0.58, 0.73)
        case .blue: (0.55, 0.78, 1.0)
        }
    }

    var nsColor: NSColor {
        let parts = components
        return NSColor(deviceRed: parts.red, green: parts.green, blue: parts.blue, alpha: 1)
    }

    var title: String {
        switch self {
        case .yellow: ReaderStrings.Colors.yellow
        case .green: ReaderStrings.Colors.green
        case .pink: ReaderStrings.Colors.pink
        case .blue: ReaderStrings.Colors.blue
        }
    }

    static func nearest(to color: NSColor?) -> HighlightColor? {
        guard let rgb = color?.usingColorSpace(.deviceRGB) else {
            return nil
        }
        let scored = allCases.map { candidate -> (HighlightColor, CGFloat) in
            let parts = candidate.components
            let distance = pow(parts.red - rgb.redComponent, 2) + pow(parts.green - rgb.greenComponent, 2)
                + pow(parts.blue - rgb.blueComponent, 2)
            return (candidate, distance)
        }
        guard let best = scored.min(by: { $0.1 < $1.1 }), best.1 < 0.03 else {
            return nil
        }
        return best.0
    }

    var swatch: NSImage {
        let parts = components
        let image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            let circle = NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1))
            NSColor(deviceRed: parts.red, green: parts.green, blue: parts.blue, alpha: 1).setFill()
            circle.fill()
            NSColor.black.withAlphaComponent(0.18).setStroke()
            circle.lineWidth = 0.5
            circle.stroke()
            return true
        }
        image.isTemplate = false
        return image
    }
}
