import AppKit

nonisolated final class MarkdownTableCellText: @unchecked Sendable {
    private let storage: NSTextStorage
    private let layoutManager: NSLayoutManager
    private let container: NSTextContainer
    private let backgrounds: [(range: NSRange, isError: Bool)]
    private let lineHeight: CGFloat
    private var laidOutWidth: CGFloat
    private var heights: [CGFloat: CGFloat] = [:]
    let naturalWidth: CGFloat

    init(string: NSAttributedString, alignment: NSTextAlignment, lineHeight: CGFloat) {
        let full = NSRange(location: 0, length: string.length)
        let measured = NSMutableAttributedString(attributedString: string)
        let measuring = NSMutableParagraphStyle()
        measuring.minimumLineHeight = lineHeight
        measuring.lineBreakMode = .byWordWrapping
        measured.addAttribute(.paragraphStyle, value: measuring, range: full)
        var backgrounds: [(range: NSRange, isError: Bool)] = []
        measured.enumerateAttribute(.markdownInlineBackground, in: full) { value, range, _ in
            guard let kind = value as? MarkdownInlineBackground else { return }
            backgrounds.append((range, kind == .error))
        }
        let storage = NSTextStorage(attributedString: measured)
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: 100_000, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: container)
        naturalWidth = string.length == 0 ? 0 : ceil(layoutManager.usedRect(for: container).width)
        if alignment != .left, alignment != .natural {
            let aligned = NSMutableParagraphStyle()
            aligned.setParagraphStyle(measuring)
            aligned.alignment = alignment
            storage.addAttribute(.paragraphStyle, value: aligned, range: full)
        }
        self.storage = storage
        self.layoutManager = layoutManager
        self.container = container
        self.backgrounds = backgrounds
        self.lineHeight = lineHeight
        laidOutWidth = 100_000
    }

    private func prepare(width: CGFloat) {
        let target = max(1, width)
        guard abs(laidOutWidth - target) > 0.01 else { return }
        laidOutWidth = target
        container.size = CGSize(width: target, height: CGFloat.greatestFiniteMagnitude)
        layoutManager.ensureLayout(for: container)
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        if let cached = heights[width] { return cached }
        prepare(width: width)
        let used = storage.length == 0 ? 0 : layoutManager.usedRect(for: container).height
        let height = max(lineHeight, ceil(used))
        heights[width] = height
        return height
    }

    var plainText: String { storage.string }

    func draw(at origin: CGPoint, width: CGFloat, in context: CGContext) {
        guard storage.length > 0 else { return }
        prepare(width: width)
        let glyphs = layoutManager.glyphRange(for: container)
        for background in backgrounds {
            let glyphRange = layoutManager.glyphRange(forCharacterRange: background.range, actualCharacterRange: nil)
            guard glyphRange.length > 0 else { continue }
            var visibleFont: NSFont?
            storage.enumerateAttribute(.font, in: background.range) { value, _, stop in
                if let font = value as? NSFont, font.pointSize > 1 {
                    visibleFont = font
                    stop.pointee = true
                }
            }
            let font = visibleFont ?? NSFont.monospacedSystemFont(ofSize: MarkdownPalette.inlineCodeSize, weight: .regular)
            layoutManager.enumerateLineFragments(forGlyphRange: glyphRange) { lineRect, _, _, lineGlyphs, _ in
                let overlap = NSIntersectionRange(lineGlyphs, glyphRange)
                guard overlap.length > 0 else { return }
                let bounds = self.layoutManager.boundingRect(forGlyphRange: overlap, in: self.container)
                let baseline = lineRect.minY + self.layoutManager.location(forGlyphAt: overlap.location).y
                let rect = CGRect(
                    x: origin.x + bounds.minX - 1,
                    y: origin.y + baseline - font.ascender - 2.5,
                    width: bounds.width + 2,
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
                let color = background.isError ? MarkdownPalette.errorBackground : MarkdownPalette.inlineCodeBackground
                context.setFillColor(color.cgColor)
                context.fillPath()
            }
        }
        layoutManager.drawGlyphs(forGlyphRange: glyphs, at: origin)
    }
}

nonisolated final class MarkdownTableLayout: @unchecked Sendable {
    let columnWidths: [CGFloat]
    let rowHeights: [CGFloat]
    let cells: [[MarkdownTableCellText]]
    let paddingX: CGFloat
    let paddingY: CGFloat

    init(columnWidths: [CGFloat], rowHeights: [CGFloat], cells: [[MarkdownTableCellText]], paddingX: CGFloat, paddingY: CGFloat) {
        self.columnWidths = columnWidths
        self.rowHeights = rowHeights
        self.cells = cells
        self.paddingX = paddingX
        self.paddingY = paddingY
    }

    var tableWidth: CGFloat { columnWidths.reduce(0, +) }

    func columnStart(_ column: Int) -> CGFloat {
        columnWidths.prefix(column).reduce(0, +)
    }

    func column(at x: CGFloat) -> Int {
        var start: CGFloat = 0
        for (index, width) in columnWidths.enumerated() {
            if x < start + width { return index }
            start += width
        }
        return max(0, columnWidths.count - 1)
    }

    static func fit(_ natural: [CGFloat], into available: CGFloat, minimum: CGFloat) -> [CGFloat] {
        let total = natural.reduce(0, +)
        guard total > available, !natural.isEmpty else { return natural }
        var widths = natural
        var remaining = available
        var flexible = Set(natural.indices)
        while !flexible.isEmpty {
            let fair = remaining / CGFloat(flexible.count)
            let narrow = flexible.filter { natural[$0] <= fair }
            guard !narrow.isEmpty else { break }
            for index in narrow {
                widths[index] = natural[index]
                remaining -= natural[index]
                flexible.remove(index)
            }
        }
        let flexibleTotal = flexible.map { natural[$0] }.reduce(0, +)
        for index in flexible {
            widths[index] = max(minimum, floor(remaining * natural[index] / max(flexibleTotal, 1)))
        }
        return widths
    }
}

nonisolated struct MarkdownTableRowDecoration: @unchecked Sendable {
    let layout: MarkdownTableLayout
    let row: Int
    let isLast: Bool
    let top: CGFloat
    let cellRanges: [NSRange]
}

nonisolated struct MarkdownTableRowInput: Sendable {
    let source: String
    let lineOffset: Int
    let isLastLine: Bool
}

final class MarkdownTableRenderer {
    static let shared = MarkdownTableRenderer()

    private final class Model {
        let cells: [[MarkdownTableCellText]]
        var layouts: [CGFloat: MarkdownTableLayout] = [:]

        init(cells: [[MarkdownTableCellText]]) {
            self.cells = cells
        }
    }

    private var models: [String: Model] = [:]
    private var sourceFontSizes: [String: CGFloat] = [:]
    private let modelLimit = 96

    func sourceFontSize(for source: String, available: CGFloat, theme: MarkdownTheme) -> CGFloat {
        let key = "\(Int(available))\u{0}" + source
        if let cached = sourceFontSizes[key] { return cached }
        var widest = 0
        for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
            widest = max(widest, MarkdownTableSyntax.displayWidth(String(line)))
        }
        let advance = ("0" as NSString).size(withAttributes: [.font: theme.codeFont]).width / theme.codeSize
        var size = theme.codeSize
        if widest > 0, advance > 0 {
            let fitting = available / (CGFloat(widest + 1) * advance)
            size = min(theme.codeSize, max(theme.minimumTableSourceSize, (fitting * 2).rounded(.down) / 2))
        }
        if sourceFontSizes.count >= modelLimit { sourceFontSizes.removeAll(keepingCapacity: true) }
        sourceFontSizes[key] = size
        return size
    }

    func layout(source: String, width: CGFloat, appearance: NSAppearance, styler: MarkdownStyler) -> MarkdownTableLayout? {
        let appearanceName = appearance.bestMatch(from: [.darkAqua, .aqua])?.rawValue ?? "aqua"
        let key = appearanceName + "\u{0}" + source
        let model: Model
        if let cached = models[key] {
            model = cached
        } else {
            guard let built = buildModel(source: source, appearance: appearance, styler: styler) else { return nil }
            if models.count >= modelLimit { models.removeAll(keepingCapacity: true) }
            models[key] = built
            model = built
        }
        let available = floor(max(width, 1))
        if let layout = model.layouts[available] { return layout }
        let layout = computeLayout(cells: model.cells, available: available, theme: styler.theme)
        if model.layouts.count >= 4 { model.layouts.removeAll(keepingCapacity: true) }
        model.layouts[available] = layout
        return layout
    }

    private func buildModel(source: String, appearance: NSAppearance, styler: MarkdownStyler) -> Model? {
        let lines = source.components(separatedBy: "\n").map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
        guard lines.count >= 2 else { return nil }
        let delimiterUnits = Array(lines[1].utf16)
        guard let alignments = MarkdownTableSyntax.alignments(units: delimiterUnits, start: 0, end: delimiterUnits.count) else {
            return nil
        }
        let columns = alignments.count
        var cells: [[MarkdownTableCellText]] = []
        for (index, line) in lines.enumerated() where index != 1 {
            let units = Array(line.utf16)
            let syntax = MarkdownTableSyntax.row(units: units, start: 0, end: units.count)
            var row: [MarkdownTableCellText] = []
            for column in 0..<columns {
                let text: String
                if column < syntax.cells.count {
                    let range = syntax.cells[column]
                    text = String(decoding: units[range.location..<NSMaxRange(range)], as: UTF16.self)
                } else {
                    text = ""
                }
                let alignment: NSTextAlignment
                switch alignments[column] {
                case .center: alignment = .center
                case .right: alignment = .right
                case .left, .none: alignment = .left
                }
                let string = styler.tableCellString(text, isHeader: index == 0, appearance: appearance)
                row.append(MarkdownTableCellText(string: string, alignment: alignment, lineHeight: styler.theme.tableCellLineHeight))
            }
            cells.append(row)
        }
        return Model(cells: cells)
    }

    private func computeLayout(cells: [[MarkdownTableCellText]], available: CGFloat, theme: MarkdownTheme) -> MarkdownTableLayout {
        let columns = cells.first?.count ?? 0
        let paddingX = theme.tableCellPaddingX
        let paddingY = theme.tableCellPaddingY
        var natural = [CGFloat](repeating: theme.tableMinimumColumnWidth, count: columns)
        for row in cells {
            for (column, cell) in row.enumerated() {
                natural[column] = max(natural[column], cell.naturalWidth + paddingX * 2 + 1)
            }
        }
        let widths = MarkdownTableLayout.fit(natural.map { ceil($0) }, into: available - 1, minimum: theme.tableMinimumColumnWidth)
        var heights: [CGFloat] = []
        for row in cells {
            var height = theme.tableCellLineHeight
            for (column, cell) in row.enumerated() {
                height = max(height, cell.height(forWidth: widths[column] - paddingX * 2))
            }
            heights.append(ceil(height + paddingY * 2))
        }
        return MarkdownTableLayout(columnWidths: widths, rowHeights: heights, cells: cells, paddingX: paddingX, paddingY: paddingY)
    }

    func clear() {
        models.removeAll()
    }
}

extension MarkdownStyler {
    func tableCellString(_ text: String, isHeader: Bool, appearance: NSAppearance) -> NSAttributedString {
        let size = theme.bodySize
        let weight: NSFont.Weight = isHeader ? .semibold : .regular
        let result = NSMutableAttributedString(
            string: text,
            attributes: [.font: theme.font(size: size, weight: weight), .foregroundColor: theme.textColor]
        )
        let units = Array(text.utf16)
        let spans = MarkdownInlineScanner.scan(units: units, start: 0, end: units.count)
        applyInline(
            result,
            spans: spans,
            context: MarkdownInlineContext(
                contentLength: units.count,
                selection: nil,
                appearance: appearance,
                baseSize: size,
                isHeading: isHeader,
                contentColor: theme.textColor,
                containerWidth: 0,
                images: nil,
                rendersImages: false
            )
        )
        for span in spans where span.kind == .code {
            var index = span.contentRange.location
            while index + 1 < NSMaxRange(span.contentRange) {
                if units[index] == UTF16Unit.backslash, units[index + 1] == UTF16Unit.pipe {
                    hide(result, NSRange(location: index, length: 1))
                    index += 2
                    continue
                }
                index += 1
            }
        }
        return result
    }

    func styleTableRow(_ result: NSMutableAttributedString, units: [UInt16], input: MarkdownParagraphInput) {
        guard let table = input.table else { return }
        if input.selection != nil {
            styleRawTableRow(result, units: units, input: input, table: table)
            return
        }
        let all = NSRange(location: 0, length: result.length)
        if input.context == .tableDelimiter {
            hide(result, all)
            result.addAttribute(.paragraphStyle, value: theme.paragraphStyle(lineHeight: 0, collapsed: true), range: all)
            return
        }
        guard
            let layout = MarkdownTableRenderer.shared.layout(
                source: table.source,
                width: input.containerWidth,
                appearance: input.appearance,
                styler: self
            )
        else {
            styleRawTableRow(result, units: units, input: input, table: table)
            return
        }
        let row = table.lineOffset == 0 ? 0 : table.lineOffset - 1
        guard layout.rowHeights.indices.contains(row) else {
            styleRawTableRow(result, units: units, input: input, table: table)
            return
        }
        hide(result, all)
        let top = row == 0 ? theme.tableMargin : 0
        let bottom = table.isLastLine ? theme.tableMargin : 0
        result.addAttribute(
            .paragraphStyle,
            value: theme.paragraphStyle(lineHeight: layout.rowHeights[row], spacingBefore: top, spacingAfter: bottom),
            range: all
        )
        let syntax = MarkdownTableSyntax.row(units: units, start: 0, end: input.contentLength)
        result.addAttribute(
            .markdownTableRow,
            value: MarkdownTableRowDecoration(layout: layout, row: row, isLast: table.isLastLine, top: top, cellRanges: syntax.cells),
            range: all
        )
    }

    private func styleRawTableRow(_ result: NSMutableAttributedString, units: [UInt16], input: MarkdownParagraphInput, table: MarkdownTableRowInput) {
        let all = NSRange(location: 0, length: result.length)
        let size = MarkdownTableRenderer.shared.sourceFontSize(
            for: table.source,
            available: input.containerWidth - theme.blockPadding * 2,
            theme: theme
        )
        result.addAttributes(
            [
                .font: size == theme.codeSize ? theme.codeFont : NSFont.monospacedSystemFont(ofSize: size, weight: .regular),
                .foregroundColor: theme.textColor,
                .paragraphStyle: theme.paragraphStyle(
                    lineHeight: theme.codeLineHeight,
                    headIndent: theme.blockPadding,
                    firstLineHeadIndent: theme.blockPadding,
                    tailIndent: -theme.blockPadding
                ),
                .markdownBlockDecoration: MarkdownBlockDecoration.codeBlock(isFirst: table.lineOffset == 0, isLast: table.isLastLine),
            ],
            range: all
        )
        if input.context == .tableDelimiter {
            result.addAttribute(.foregroundColor, value: theme.markerColor, range: NSRange(location: 0, length: input.contentLength))
            return
        }
        let syntax = MarkdownTableSyntax.row(units: units, start: 0, end: input.contentLength)
        if input.context == .tableHeader {
            let headerFont = NSFont.monospacedSystemFont(ofSize: size, weight: .semibold)
            for cell in syntax.cells where cell.length > 0 {
                result.addAttribute(.font, value: headerFont, range: cell)
            }
        }
        for pipe in syntax.pipes {
            result.addAttribute(.foregroundColor, value: theme.markerColor, range: NSRange(location: pipe, length: 1))
        }
    }
}
