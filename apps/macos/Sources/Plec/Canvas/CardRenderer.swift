import AppKit
import PlecCore

nonisolated struct CardFace: Hashable, Sendable {
    enum Content: Hashable, Sendable {
        case object(card: BoardCard?, fallbackTitle: String)
        case note(String)
        case file(String)
        case link(String)
    }

    var content: Content
    var width: Int64
    var height: Int64
    var color: String?

    init(node: BoardNode) {
        switch node.kind {
        case .object:
            let fallback = (node.file ?? node.objectId ?? "").split(separator: "/").last.map(String.init) ?? ""
            content = .object(card: node.card, fallbackTitle: fallback.replacingOccurrences(of: ".md", with: ""))
        case .text, .section:
            content = .note(node.text ?? "")
        case .file:
            content = .file(node.file ?? "")
        case .link:
            content = .link(node.url ?? "")
        }
        width = node.width
        height = node.height
        color = node.color
    }

    var size: CGSize {
        CGSize(width: CGFloat(width), height: CGFloat(height))
    }
}

enum CardRenderer {
    static let shadowMargin: CGFloat = 18
    static let cornerRadius: CGFloat = Metrics.cornerMedium
    static let horizontalPadding: CGFloat = 14
    static let verticalPadding: CGFloat = 12
    static let chipSize: CGFloat = 18
    static let maximumPixels: CGFloat = 4096
    static let titleFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
    static let previewFont = NSFont.systemFont(ofSize: 12)
    static let noteFont = NSFont.systemFont(ofSize: 13)
    static let noteHeadingFont = NSFont.systemFont(ofSize: 14, weight: .semibold)
    static let sectionLabelFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
    static let edgeLabelFont = NSFont.systemFont(ofSize: 11.5, weight: .medium)

    static func scaleBucket(for scale: CGFloat) -> CGFloat {
        let steps = (log2(max(scale, 0.01)) * 2).rounded(.up)
        return min(max(pow(2, steps / 2), 0.125), 4)
    }

    static func showsDetail(atBucket bucket: CGFloat) -> Bool {
        bucket >= 0.5
    }

    static func lineHeight(of font: NSFont) -> CGFloat {
        (font.ascender - font.descender + font.leading).rounded(.up)
    }

    static func cardImage(for face: CardFace, bucket: CGFloat, backingScale: CGFloat, palette: CanvasPalette) -> CGImage? {
        let size = face.size
        let canvas = CGSize(width: size.width + shadowMargin * 2, height: size.height + shadowMargin * 2)
        let detailed = showsDetail(atBucket: bucket)
        return drawImage(size: canvas, pixelScale: bucket * backingScale, palette: palette) { context, pixelScale in
            let cardRect = CGRect(x: shadowMargin, y: shadowMargin, width: size.width, height: size.height)
            drawCardBody(face: face, in: cardRect, context: context, pixelScale: pixelScale, detailed: detailed, palette: palette)
            let inner = cardRect.insetBy(dx: horizontalPadding, dy: verticalPadding)
            guard inner.width > 4, inner.height > 4 else { return }
            if detailed {
                drawDetail(face: face, in: inner, palette: palette)
            } else {
                drawSkeleton(face: face, in: inner, context: context, palette: palette)
            }
        }
    }

    static func labelImage(
        text: String,
        font: NSFont,
        color: NSColor,
        pill: (fill: CGColor, border: CGColor)?,
        bucket: CGFloat,
        backingScale: CGFloat,
        palette: CanvasPalette
    ) -> (image: CGImage, size: CGSize)? {
        let attributed = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        let textSize = attributed.boundingRect(with: CGSize(width: 2000, height: 200), options: [.usesLineFragmentOrigin]).size
        let padding = pill == nil ? CGSize(width: 1, height: 0) : CGSize(width: 7, height: 3)
        let size = CGSize(width: ceil(textSize.width) + padding.width * 2, height: ceil(textSize.height) + padding.height * 2)
        let image = drawImage(size: size, pixelScale: bucket * backingScale, palette: palette) { context, pixelScale in
            if let pill {
                let rect = CGRect(origin: .zero, size: size).insetBy(dx: 0.5 / pixelScale, dy: 0.5 / pixelScale)
                let path = CGPath(roundedRect: rect, cornerWidth: rect.height / 2, cornerHeight: rect.height / 2, transform: nil)
                context.addPath(path)
                context.setFillColor(pill.fill)
                context.fillPath()
                context.addPath(path)
                context.setStrokeColor(pill.border)
                context.setLineWidth(1 / pixelScale)
                context.strokePath()
            }
            attributed.draw(at: CGPoint(x: padding.width, y: padding.height))
        }
        return image.map { ($0, size) }
    }

    private static func drawImage(
        size: CGSize,
        pixelScale requestedScale: CGFloat,
        palette: CanvasPalette,
        draw: (CGContext, CGFloat) -> Void
    ) -> CGImage? {
        let largest = max(size.width, size.height, 1)
        let pixelScale = min(requestedScale, maximumPixels / largest)
        let pixelWidth = Int((size.width * pixelScale).rounded(.up))
        let pixelHeight = Int((size.height * pixelScale).rounded(.up))
        guard pixelWidth > 0, pixelHeight > 0,
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil,
                  width: pixelWidth,
                  height: pixelHeight,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
              )
        else { return nil }
        context.translateBy(x: 0, y: CGFloat(pixelHeight))
        context.scaleBy(x: pixelScale, y: -pixelScale)
        let graphics = NSGraphicsContext(cgContext: context, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        palette.appearance.performAsCurrentDrawingAppearance {
            draw(context, pixelScale)
        }
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }

    private static func drawCardBody(
        face: CardFace,
        in rect: CGRect,
        context: CGContext,
        pixelScale: CGFloat,
        detailed: Bool,
        palette: CanvasPalette
    ) {
        let colors = palette.cardColors(for: face.color)
        let path = CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
        let isMissing: Bool
        if case .object(nil, _) = face.content {
            isMissing = true
        } else {
            isMissing = false
        }
        if detailed && !isMissing {
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -4 * pixelScale), blur: 14 * pixelScale, color: palette.shadowFar)
            context.addPath(path)
            context.setFillColor(colors.fill)
            context.fillPath()
            context.restoreGState()
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -1 * pixelScale), blur: 2 * pixelScale, color: palette.shadowNear)
            context.addPath(path)
            context.setFillColor(colors.fill)
            context.fillPath()
            context.restoreGState()
        }
        context.addPath(path)
        context.setFillColor(isMissing ? colors.fill.copy(alpha: 0.55) ?? colors.fill : colors.fill)
        context.fillPath()
        let hairline = 1 / pixelScale
        let borderRect = rect.insetBy(dx: hairline / 2, dy: hairline / 2)
        context.addPath(CGPath(roundedRect: borderRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil))
        context.setLineWidth(isMissing ? max(hairline, 1) : hairline)
        if isMissing {
            context.setLineDash(phase: 0, lengths: [5, 4])
            context.setStrokeColor(palette.tertiaryText.cgColor)
        } else {
            context.setStrokeColor(colors.border)
        }
        context.strokePath()
        context.setLineDash(phase: 0, lengths: [])
    }

    private struct Header {
        var symbol: String
        var tint: NSColor
        var title: String
        var titleColor: NSColor
        var body: String
        var bodyColor: NSColor
    }

    private static func header(for face: CardFace, palette: CanvasPalette) -> Header? {
        switch face.content {
        case .object(let card?, _):
            return Header(
                symbol: palette.objectSymbol(card.objectType),
                tint: palette.objectTint(card.objectType),
                title: card.title,
                titleColor: palette.primaryText,
                body: collapsed(card.preview),
                bodyColor: palette.secondaryText
            )
        case .object(nil, let fallbackTitle):
            return Header(
                symbol: "questionmark.square.dashed",
                tint: palette.tertiaryText,
                title: fallbackTitle,
                titleColor: palette.secondaryText,
                body: CanvasStrings.Content.missingObject,
                bodyColor: palette.tertiaryText
            )
        case .file(let path):
            let name = path.split(separator: "/").last.map(String.init) ?? path
            return Header(symbol: "doc", tint: palette.secondaryText, title: name, titleColor: palette.primaryText, body: path, bodyColor: palette.secondaryText)
        case .link(let url):
            let host = URL(string: url)?.host() ?? url
            return Header(symbol: "link", tint: palette.secondaryText, title: host, titleColor: palette.primaryText, body: url, bodyColor: palette.secondaryText)
        case .note:
            return nil
        }
    }

    private static func drawDetail(face: CardFace, in inner: CGRect, palette: CanvasPalette) {
        guard let header = header(for: face, palette: palette) else {
            if case .note(let text) = face.content {
                drawNote(text, in: inner, palette: palette)
            }
            return
        }
        let chip = CGRect(x: inner.minX, y: inner.minY, width: chipSize, height: chipSize)
        let chipPath = NSBezierPath(roundedRect: chip, xRadius: 5, yRadius: 5)
        header.tint.withAlphaComponent(palette.isDark ? 0.22 : 0.14).setFill()
        chipPath.fill()
        let configuration = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [header.tint]))
        if let symbol = NSImage(systemSymbolName: header.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration) {
            let symbolSize = symbol.size
            let symbolRect = CGRect(
                x: chip.midX - symbolSize.width / 2,
                y: chip.midY - symbolSize.height / 2,
                width: symbolSize.width,
                height: symbolSize.height
            )
            symbol.draw(in: symbolRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        let titleLine = lineHeight(of: titleFont)
        let titleX = chip.maxX + 8
        let titleRect = CGRect(x: titleX, y: inner.minY + (chipSize - titleLine) / 2, width: inner.maxX - titleX, height: titleLine * 2)
        let titleUsed = drawText(header.title, font: titleFont, color: header.titleColor, in: titleRect, maximumLines: 2)
        let bodyTop = max(chip.maxY, titleRect.minY + titleUsed) + 6
        let bodyLine = lineHeight(of: previewFont)
        let availableLines = Int(((inner.maxY - bodyTop) / bodyLine).rounded(.down))
        guard availableLines > 0, !header.body.isEmpty else { return }
        let bodyRect = CGRect(x: inner.minX, y: bodyTop, width: inner.width, height: CGFloat(min(availableLines, 3)) * bodyLine)
        drawText(header.body, font: previewFont, color: header.bodyColor, in: bodyRect, maximumLines: min(availableLines, 3))
    }

    @discardableResult
    private static func drawText(_ text: String, font: NSFont, color: NSColor, in rect: CGRect, maximumLines: Int) -> CGFloat {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        let line = lineHeight(of: font)
        paragraph.minimumLineHeight = line
        paragraph.maximumLineHeight = line
        let attributed = NSAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph,
        ])
        let bounded = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: min(rect.height, line * CGFloat(maximumLines)))
        let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
        let used = attributed.boundingRect(with: bounded.size, options: options).height
        attributed.draw(with: bounded, options: options, context: nil)
        return min(used, bounded.height)
    }

    static func noteAttributedText(_ text: String, palette: CanvasPalette) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let lines = text.components(separatedBy: "\n")
        for (index, rawLine) in lines.enumerated() {
            var line = rawLine
            var font = noteFont
            if line.hasPrefix("#") {
                line = String(line.drop { $0 == "#" }).trimmingCharacters(in: .whitespaces)
                font = noteHeadingFont
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                line = "\u{2022} " + line.dropFirst(2)
            }
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byWordWrapping
            paragraph.minimumLineHeight = lineHeight(of: font)
            paragraph.maximumLineHeight = lineHeight(of: font)
            let suffix = index < lines.count - 1 ? "\n" : ""
            result.append(NSAttributedString(string: line + suffix, attributes: [
                .font: font,
                .foregroundColor: palette.primaryText,
                .paragraphStyle: paragraph,
            ]))
        }
        return result
    }

    private static func drawNote(_ text: String, in inner: CGRect, palette: CanvasPalette) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            drawText(CanvasStrings.Content.emptyNote, font: noteFont, color: palette.tertiaryText, in: inner, maximumLines: 1)
            return
        }
        let attributed = noteAttributedText(text, palette: palette)
        let line = lineHeight(of: noteFont)
        let visibleLines = max(1, Int((inner.height / line).rounded(.down)))
        let bounded = CGRect(x: inner.minX, y: inner.minY, width: inner.width, height: CGFloat(visibleLines) * line)
        attributed.draw(with: bounded, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
    }

    static func noteTextHeight(_ text: String, width: CGFloat, palette: CanvasPalette) -> CGFloat {
        let attributed = noteAttributedText(text.isEmpty ? " " : text, palette: palette)
        return ceil(attributed.boundingRect(with: CGSize(width: width, height: 100_000), options: [.usesLineFragmentOrigin]).height)
    }

    private static func drawSkeleton(face: CardFace, in inner: CGRect, context: CGContext, palette: CanvasPalette) {
        let barHeight: CGFloat = 7
        var top = inner.minY
        var bodyFraction: CGFloat = 0.9
        if let header = header(for: face, palette: palette) {
            let chip = CGRect(x: inner.minX, y: inner.minY, width: chipSize, height: chipSize)
            context.addPath(CGPath(roundedRect: chip, cornerWidth: 5, cornerHeight: 5, transform: nil))
            context.setFillColor(header.tint.withAlphaComponent(0.55).cgColor)
            context.fillPath()
            let titleWidth = min(inner.width - chipSize - 8, CGFloat(header.title.count) * 6.5 + 12)
            let titleBar = CGRect(x: chip.maxX + 8, y: chip.midY - barHeight / 2 - 1, width: max(titleWidth, 12), height: barHeight + 2)
            context.addPath(CGPath(roundedRect: titleBar, cornerWidth: 3, cornerHeight: 3, transform: nil))
            context.setFillColor(palette.primaryText.withAlphaComponent(0.35).cgColor)
            context.fillPath()
            top = chip.maxY + 10
            bodyFraction = header.body.isEmpty ? 0 : min(1, CGFloat(header.body.count) / 120 + 0.4)
        } else if case .note(let text) = face.content {
            bodyFraction = text.isEmpty ? 0 : min(1, CGFloat(text.count) / 60 + 0.3)
        }
        context.setFillColor(palette.skeleton)
        var lineIndex = 0
        while top + barHeight <= inner.maxY, lineIndex < 4, bodyFraction > 0 {
            let width = inner.width * (lineIndex == 3 ? 0.55 : bodyFraction)
            context.addPath(CGPath(roundedRect: CGRect(x: inner.minX, y: top, width: width, height: barHeight), cornerWidth: 3, cornerHeight: 3, transform: nil))
            context.fillPath()
            top += barHeight + 8
            lineIndex += 1
        }
    }

    private static func collapsed(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

final class CanvasImageCache {
    private struct Entry {
        var image: CGImage
        var cost: Int
        var stamp: UInt64
    }

    private var entries: [AnyHashable: Entry] = [:]
    private var totalCost = 0
    private var clock: UInt64 = 0
    let budget: Int

    init(budget: Int) {
        self.budget = budget
    }

    var count: Int {
        entries.count
    }

    func image(for key: some Hashable) -> CGImage? {
        let key = AnyHashable(key)
        guard var entry = entries[key] else { return nil }
        clock += 1
        entry.stamp = clock
        entries[key] = entry
        return entry.image
    }

    func insert(_ image: CGImage, for key: some Hashable) {
        let key = AnyHashable(key)
        clock += 1
        let cost = image.bytesPerRow * image.height
        if let previous = entries[key] {
            totalCost -= previous.cost
        }
        entries[key] = Entry(image: image, cost: cost, stamp: clock)
        totalCost += cost
        if totalCost > budget {
            evict(to: budget * 3 / 4)
        }
    }

    func removeAll() {
        entries.removeAll()
        totalCost = 0
    }

    private func evict(to target: Int) {
        let ordered = entries.sorted { $0.value.stamp < $1.value.stamp }
        for (key, entry) in ordered where totalCost > target {
            entries.removeValue(forKey: key)
            totalCost -= entry.cost
        }
    }
}
