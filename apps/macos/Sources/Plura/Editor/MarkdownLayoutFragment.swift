import AppKit

nonisolated final class MarkdownLayoutFragment: NSTextLayoutFragment {
    private var paragraphString: NSAttributedString? {
        (textElement as? NSTextParagraph)?.attributedString
    }

    private var blockDecoration: MarkdownBlockDecoration? {
        guard let string = paragraphString, string.length > 0 else { return nil }
        return string.attribute(.markdownBlockDecoration, at: 0, effectiveRange: nil) as? MarkdownBlockDecoration
    }

    var tableRow: MarkdownTableRowDecoration? {
        guard let string = paragraphString, string.length > 0 else { return nil }
        return string.attribute(.markdownTableRow, at: 0, effectiveRange: nil) as? MarkdownTableRowDecoration
    }

    private var containerWidth: CGFloat {
        textLayoutManager?.textContainer?.size.width ?? layoutFragmentFrame.width
    }

    private var blockRect: CGRect {
        let frame = layoutFragmentFrame
        return CGRect(x: -frame.minX, y: 0, width: containerWidth, height: frame.height)
    }

    override var renderingSurfaceBounds: CGRect {
        let base = super.renderingSurfaceBounds
        if let row = tableRow {
            let frame = layoutFragmentFrame
            let table = CGRect(x: -frame.minX, y: 0, width: max(containerWidth, row.layout.tableWidth), height: frame.height)
            return base.union(table).insetBy(dx: -4, dy: -2)
        }
        guard blockDecoration != nil || hasInlineBackgrounds else { return base }
        return base.union(blockRect).insetBy(dx: -4, dy: -2)
    }

    private var hasInlineBackgrounds: Bool {
        guard let string = paragraphString, string.length > 0 else { return false }
        var found = false
        string.enumerateAttribute(.markdownInlineBackground, in: NSRange(location: 0, length: string.length)) { value, _, stop in
            if value != nil {
                found = true
                stop.pointee = true
            }
        }
        return found
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        context.saveGState()
        context.translateBy(x: point.x, y: point.y)
        if let row = tableRow {
            drawTableRow(row, in: context)
            context.restoreGState()
            return
        }
        drawBlockDecoration(in: context)
        drawInlineBackgrounds(in: context)
        context.restoreGState()
        super.draw(at: point, in: context)
    }

    private func drawTableRow(_ row: MarkdownTableRowDecoration, in context: CGContext) {
        let layout = row.layout
        guard layout.rowHeights.indices.contains(row.row), layout.cells.indices.contains(row.row) else { return }
        let device = context.convertToDeviceSpace(CGSize(width: 1, height: 1))
        let hairline = 1 / max(1, abs(device.width))
        let rect = CGRect(x: -layoutFragmentFrame.minX, y: row.top, width: layout.tableWidth, height: layout.rowHeights[row.row])
        let radius = MarkdownPalette.tableCornerRadius
        let isFirst = row.row == 0
        let isLast = row.isLast
        if isFirst {
            var corners: CACornerMask = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
            if isLast { corners.formUnion([.layerMinXMaxYCorner, .layerMaxXMaxYCorner]) }
            context.addPath(Self.roundedPath(rect, radius: radius, corners: corners))
            context.setFillColor(MarkdownPalette.tableHeaderBackground.cgColor)
            context.fillPath()
        }
        let inset = hairline / 2
        let minX = rect.minX + inset
        let maxX = rect.maxX - inset
        let topY = rect.minY + (isFirst ? inset : 0)
        let bottomY = rect.maxY - inset
        let path = CGMutablePath()
        if isFirst {
            path.move(to: CGPoint(x: minX, y: topY + radius))
            path.addArc(tangent1End: CGPoint(x: minX, y: topY), tangent2End: CGPoint(x: minX + radius, y: topY), radius: radius)
            path.addLine(to: CGPoint(x: maxX - radius, y: topY))
            path.addArc(tangent1End: CGPoint(x: maxX, y: topY), tangent2End: CGPoint(x: maxX, y: topY + radius), radius: radius)
        } else {
            path.move(to: CGPoint(x: maxX, y: topY))
        }
        if isLast {
            path.addLine(to: CGPoint(x: maxX, y: bottomY - radius))
            path.addArc(tangent1End: CGPoint(x: maxX, y: bottomY), tangent2End: CGPoint(x: maxX - radius, y: bottomY), radius: radius)
            path.addLine(to: CGPoint(x: minX + radius, y: bottomY))
            path.addArc(tangent1End: CGPoint(x: minX, y: bottomY), tangent2End: CGPoint(x: minX, y: bottomY - radius), radius: radius)
        } else {
            path.addLine(to: CGPoint(x: maxX, y: bottomY))
            path.addLine(to: CGPoint(x: minX, y: bottomY))
        }
        path.addLine(to: CGPoint(x: minX, y: isFirst ? topY + radius : topY))
        for column in 1..<max(1, layout.columnWidths.count) {
            let x = (rect.minX + layout.columnStart(column)).rounded(.down) + inset
            path.move(to: CGPoint(x: x, y: rect.minY))
            path.addLine(to: CGPoint(x: x, y: rect.maxY))
        }
        context.addPath(path)
        context.setStrokeColor(MarkdownPalette.tableBorder.cgColor)
        context.setLineWidth(hairline)
        context.strokePath()
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        for (column, cell) in layout.cells[row.row].enumerated() where column < layout.columnWidths.count {
            let origin = CGPoint(x: rect.minX + layout.columnStart(column) + layout.paddingX, y: rect.minY + layout.paddingY)
            cell.draw(at: origin, width: layout.columnWidths[column] - layout.paddingX * 2, in: context)
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawBlockDecoration(in context: CGContext) {
        guard let decoration = blockDecoration else { return }
        let rect = blockRect
        switch decoration {
        case .codeBlock(let isFirst, let isLast):
            var corners: CACornerMask = []
            if isFirst { corners.formUnion([.layerMinXMinYCorner, .layerMaxXMinYCorner]) }
            if isLast { corners.formUnion([.layerMinXMaxYCorner, .layerMaxXMaxYCorner]) }
            let path = Self.roundedPath(rect, radius: MarkdownPalette.codeCornerRadius, corners: corners)
            context.addPath(path)
            context.setFillColor(MarkdownPalette.codeBlockBackground.cgColor)
            context.fillPath()
        case .quote(let depth):
            context.setFillColor(MarkdownPalette.quoteBarColor.cgColor)
            for level in 0..<depth {
                let bar = CGRect(x: rect.minX + 3 + CGFloat(level) * MarkdownPalette.quoteIndent, y: rect.minY, width: 3, height: rect.height)
                context.addPath(CGPath(roundedRect: bar, cornerWidth: 1.5, cornerHeight: 1.5, transform: nil))
                context.fillPath()
            }
        case .horizontalRule:
            let lineY = (rect.midY).rounded(.down) + 0.5
            context.setStrokeColor(MarkdownPalette.ruleColor.cgColor)
            context.setLineWidth(1)
            context.move(to: CGPoint(x: rect.minX, y: lineY))
            context.addLine(to: CGPoint(x: rect.maxX, y: lineY))
            context.strokePath()
        }
    }

    private func drawInlineBackgrounds(in context: CGContext) {
        guard let string = paragraphString, string.length > 0 else { return }
        string.enumerateAttribute(.markdownInlineBackground, in: NSRange(location: 0, length: string.length)) { value, range, _ in
            guard let kind = value as? MarkdownInlineBackground else { return }
            let color = kind == .error ? MarkdownPalette.errorBackground : MarkdownPalette.inlineCodeBackground
            let font = Self.contentFont(in: string, range: range) ?? NSFont.monospacedSystemFont(ofSize: MarkdownPalette.inlineCodeSize, weight: .regular)
            for line in textLineFragments {
                let lineRange = line.characterRange
                let overlap = NSIntersectionRange(lineRange, range)
                guard overlap.length > 0 else { continue }
                let startX = line.locationForCharacter(at: overlap.location).x
                let endX: CGFloat
                if NSMaxRange(overlap) >= NSMaxRange(lineRange) {
                    endX = line.locationForCharacter(at: max(overlap.location, NSMaxRange(overlap) - 1)).x
                        + Self.advance(of: string, at: NSMaxRange(overlap) - 1, line: line)
                } else {
                    endX = line.locationForCharacter(at: NSMaxRange(overlap)).x
                }
                let bounds = line.typographicBounds
                let baseline = bounds.minY + line.glyphOrigin.y
                let rect = CGRect(
                    x: bounds.minX + startX - 1,
                    y: baseline - font.ascender - 2.5,
                    width: max(0, endX - startX) + 2,
                    height: font.ascender - font.descender + 5
                )
                context.addPath(
                    CGPath(
                        roundedRect: rect,
                        cornerWidth: MarkdownPalette.inlineCodeCornerRadius,
                        cornerHeight: MarkdownPalette.inlineCodeCornerRadius,
                        transform: nil
                    )
                )
                context.setFillColor(color.cgColor)
                context.fillPath()
            }
        }
    }

    private static func contentFont(in string: NSAttributedString, range: NSRange) -> NSFont? {
        var result: NSFont?
        string.enumerateAttribute(.font, in: range) { value, _, stop in
            if let font = value as? NSFont, font.pointSize > 1 {
                result = font
                stop.pointee = true
            }
        }
        return result
    }

    private static func advance(of string: NSAttributedString, at index: Int, line: NSTextLineFragment) -> CGFloat {
        guard index >= 0, index < string.length else { return 0 }
        let next = line.locationForCharacter(at: index + 1).x
        let current = line.locationForCharacter(at: index).x
        return max(0, next - current)
    }

    private static func roundedPath(_ rect: CGRect, radius: CGFloat, corners: CACornerMask) -> CGPath {
        let path = CGMutablePath()
        let topLeft = corners.contains(.layerMinXMinYCorner) ? radius : 0
        let topRight = corners.contains(.layerMaxXMinYCorner) ? radius : 0
        let bottomLeft = corners.contains(.layerMinXMaxYCorner) ? radius : 0
        let bottomRight = corners.contains(.layerMaxXMaxYCorner) ? radius : 0
        path.move(to: CGPoint(x: rect.minX + topLeft, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - topRight, y: rect.minY))
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.minY + topRight), radius: topRight)
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - bottomRight))
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY), tangent2End: CGPoint(x: rect.maxX - bottomRight, y: rect.maxY), radius: bottomRight)
        path.addLine(to: CGPoint(x: rect.minX + bottomLeft, y: rect.maxY))
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX, y: rect.maxY - bottomLeft), radius: bottomLeft)
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + topLeft))
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY), tangent2End: CGPoint(x: rect.minX + topLeft, y: rect.minY), radius: topLeft)
        path.closeSubpath()
        return path
    }
}
