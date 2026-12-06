import AppKit
@preconcurrency import SwiftMath

struct RenderedFormula {
    let image: NSImage
    let size: CGSize
    let baselineFromBottom: CGFloat

    var attachmentBounds: CGRect {
        CGRect(x: 0, y: -baselineFromBottom, width: size.width, height: size.height)
    }
}

final class FormulaRenderer {
    static let shared = FormulaRenderer()

    private var cache: [Key: RenderedFormula] = [:]
    private var failures: Set<Key> = []
    private let cacheLimit = 400

    func render(latex: String, fontSize: CGFloat, display: Bool, color: NSColor, appearance: NSAppearance) -> RenderedFormula? {
        let trimmed = latex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let appearanceName = appearance.bestMatch(from: [.darkAqua, .aqua])?.rawValue ?? "aqua"
        let key = Key(latex: trimmed, fontSize: fontSize, display: display, appearance: appearanceName)
        if let cached = cache[key] { return cached }
        if failures.contains(key) { return nil }
        var resolved = color
        appearance.performAsCurrentDrawingAppearance {
            resolved = color.usingColorSpace(.sRGB) ?? color
        }
        guard let rendered = typeset(latex: trimmed, fontSize: fontSize, display: display, color: resolved) else {
            failures.insert(key)
            return nil
        }
        if cache.count >= cacheLimit {
            cache.removeAll(keepingCapacity: true)
        }
        cache[key] = rendered
        return rendered
    }

    private func typeset(latex: String, fontSize: CGFloat, display: Bool, color: NSColor) -> RenderedFormula? {
        let label = MTMathUILabel(frame: .zero)
        label.labelMode = display ? .display : .text
        label.textAlignment = .left
        label.fontSize = fontSize
        label.textColor = color
        label.displayErrorInline = false
        label.latex = latex
        guard label.error == nil, label.mathList != nil else { return nil }
        let size = label.fittingSize
        guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite else { return nil }
        let width = ceil(size.width)
        let height = ceil(size.height)
        label.frame = CGRect(x: 0, y: 0, width: width, height: height)
        label.layout()
        guard let displayList = label.displayList else { return nil }
        let inkHeight = max(displayList.ascent + displayList.descent, fontSize / 2)
        let baseline = (height - inkHeight) / 2 + displayList.descent
        let data = label.dataWithPDF(inside: label.bounds)
        guard let image = NSImage(data: data) else { return nil }
        image.size = CGSize(width: width, height: height)
        return RenderedFormula(image: image, size: CGSize(width: width, height: height), baselineFromBottom: baseline)
    }

    private struct Key: Hashable {
        let latex: String
        let fontSize: CGFloat
        let display: Bool
        let appearance: String
    }
}
