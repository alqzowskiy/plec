import AppKit

struct MarkdownMathBlock {
    let latex: String
    let isRevealed: Bool
}

struct MarkdownParagraphInput {
    let string: String
    let contentLength: Int
    let context: MarkdownLineContext
    let selection: NSRange?
    let isLastLine: Bool
    let mathBlock: MarkdownMathBlock?
    let appearance: NSAppearance
}

struct MarkdownStyler {
    let theme: MarkdownTheme
    let formulas: FormulaRenderer

    init(theme: MarkdownTheme = .shared, formulas: FormulaRenderer = .shared) {
        self.theme = theme
        self.formulas = formulas
    }

    func attributedParagraph(_ input: MarkdownParagraphInput) -> NSAttributedString {
        let result = NSMutableAttributedString(string: input.string, attributes: theme.typingAttributes)
        let units = Array(input.string.utf16)
        if input.context.isCode {
            styleCode(result, units: units, input: input)
        } else if input.context.isMath {
            styleMathBlock(result, units: units, input: input)
        } else {
            styleText(result, units: units, input: input)
        }
        return result
    }

    private func fullRange(_ input: MarkdownParagraphInput) -> NSRange {
        NSRange(location: 0, length: (input.string as NSString).length)
    }

    private func hide(_ result: NSMutableAttributedString, _ range: NSRange, kern: CGFloat = 0) {
        guard range.length > 0 else { return }
        result.addAttributes([.font: theme.hiddenFont, .foregroundColor: NSColor.clear], range: range)
        result.removeAttribute(.underlineStyle, range: range)
        result.removeAttribute(.strikethroughStyle, range: range)
        if kern != 0 {
            result.addAttribute(.kern, value: kern, range: NSRange(location: NSMaxRange(range) - 1, length: 1))
        }
    }

    private func dim(_ result: NSMutableAttributedString, _ range: NSRange) {
        guard range.length > 0 else { return }
        result.addAttribute(.foregroundColor, value: theme.markerColor, range: range)
        result.removeAttribute(.underlineStyle, range: range)
        result.removeAttribute(.strikethroughStyle, range: range)
    }

    private func styleCode(_ result: NSMutableAttributedString, units: [UInt16], input: MarkdownParagraphInput) {
        let all = fullRange(input)
        let content = NSRange(location: 0, length: input.contentLength)
        let isFirst = input.context == .codeFenceOpen
        let isLast = input.context == .codeFenceClose || input.isLastLine
        let style = theme.paragraphStyle(
            lineHeight: theme.codeLineHeight,
            headIndent: theme.blockPadding,
            firstLineHeadIndent: theme.blockPadding,
            tailIndent: -theme.blockPadding
        )
        result.addAttributes(
            [
                .font: theme.codeFont,
                .foregroundColor: theme.textColor,
                .paragraphStyle: style,
                .markdownBlockDecoration: MarkdownBlockDecoration.codeBlock(isFirst: isFirst, isLast: isLast),
            ],
            range: all
        )
        guard input.context != .codeContent else { return }
        result.addAttributes(
            [
                .font: theme.fenceFont,
                .foregroundColor: theme.markerColor,
            ],
            range: content
        )
        guard input.selection == nil else { return }
        var fenceEnd = 0
        while fenceEnd < input.contentLength, UTF16Unit.isSpaceOrTab(units[fenceEnd]) { fenceEnd += 1 }
        while fenceEnd < input.contentLength, units[fenceEnd] == UTF16Unit.backtick || units[fenceEnd] == UTF16Unit.tilde {
            fenceEnd += 1
        }
        if input.context == .codeFenceClose {
            hide(result, content)
        } else {
            hide(result, NSRange(location: 0, length: fenceEnd))
        }
    }

    private func styleMathBlock(_ result: NSMutableAttributedString, units: [UInt16], input: MarkdownParagraphInput) {
        let all = fullRange(input)
        let isOpening = input.context == .mathOpen || input.context == .mathSingleLine
        if let block = input.mathBlock, !block.isRevealed {
            let size = theme.bodySize * theme.formulaScale
            if let formula = formulas.render(
                latex: block.latex,
                fontSize: size,
                display: true,
                color: theme.textColor,
                appearance: input.appearance
            ) {
                hide(result, all)
                if isOpening {
                    let height = max(theme.lineHeight, formula.size.height + 16)
                    result.addAttribute(
                        .paragraphStyle,
                        value: theme.paragraphStyle(lineHeight: height, alignment: .center),
                        range: all
                    )
                    if input.contentLength > 0 {
                        let attachment = NSTextAttachment()
                        attachment.image = formula.image
                        attachment.bounds = formula.attachmentBounds
                        result.replaceCharacters(
                            in: NSRange(location: 0, length: 1),
                            with: NSAttributedString(
                                string: String(Character(Unicode.Scalar(UTF16Unit.objectReplacement)!)),
                                attributes: [
                                    .attachment: attachment,
                                    .font: theme.bodyFont,
                                    .paragraphStyle: theme.paragraphStyle(lineHeight: height, alignment: .center),
                                ]
                            )
                        )
                    }
                } else {
                    result.addAttribute(.paragraphStyle, value: theme.paragraphStyle(lineHeight: 0, collapsed: true), range: all)
                }
                return
            }
        }
        let failed = input.mathBlock.map { !$0.isRevealed } ?? false
        let isFirst = isOpening
        let isLast = input.context == .mathClose || input.context == .mathSingleLine || input.isLastLine
        result.addAttributes(
            [
                .font: theme.codeFont,
                .foregroundColor: failed ? theme.errorColor : theme.secondaryColor,
                .paragraphStyle: theme.paragraphStyle(
                    lineHeight: theme.codeLineHeight,
                    headIndent: theme.blockPadding,
                    firstLineHeadIndent: theme.blockPadding,
                    tailIndent: -theme.blockPadding
                ),
                .markdownBlockDecoration: MarkdownBlockDecoration.codeBlock(isFirst: isFirst, isLast: isLast),
            ],
            range: all
        )
        let trimmed = MarkdownStructure.trimmedBounds(units: units, start: 0, end: input.contentLength)
        if isOpening, trimmed.count >= 2 {
            dim(result, NSRange(location: trimmed.lowerBound, length: 2))
        }
        if input.context == .mathClose || input.context == .mathSingleLine, trimmed.count >= 2 {
            dim(result, NSRange(location: trimmed.upperBound - 2, length: 2))
        }
    }

    private func styleText(_ result: NSMutableAttributedString, units: [UInt16], input: MarkdownParagraphInput) {
        let all = fullRange(input)
        let line = MarkdownLineScanner.scan(units: units, start: 0, end: input.contentLength, context: .text)
        let revealed = input.selection != nil
        var baseSize = theme.bodySize
        var isHeading = false
        var headingLevel = 0
        var contentColor = theme.textColor
        var listPrefixEnd: Int?
        var listParagraphBase: (lineHeight: CGFloat, indent: CGFloat)?

        switch line.block {
        case .blank, .paragraph, .code, .codeFence, .math:
            break
        case .heading(let level, let marker):
            isHeading = true
            headingLevel = level
            baseSize = theme.headingSize(level: level)
            let font = theme.font(size: baseSize, weight: .semibold)
            let height = theme.headingLineHeight(level: level)
            contentColor = level == 6 ? theme.secondaryColor : theme.textColor
            result.addAttributes(
                [
                    .font: font,
                    .foregroundColor: contentColor,
                    .paragraphStyle: theme.paragraphStyle(lineHeight: height, spacingBefore: theme.headingSpacingBefore(level: level)),
                ],
                range: all
            )
            if revealed {
                result.addAttribute(.font, value: theme.font(size: baseSize, weight: .regular), range: marker)
                dim(result, marker)
            } else {
                hide(result, marker)
            }
        case .quote(let marker):
            let depth = max(1, (0..<NSMaxRange(marker)).filter { units[$0] == UTF16Unit.greaterThan }.count)
            let indent = theme.quoteIndent * CGFloat(depth)
            result.addAttributes(
                [
                    .paragraphStyle: theme.paragraphStyle(lineHeight: theme.lineHeight, headIndent: indent, firstLineHeadIndent: indent),
                    .markdownBlockDecoration: MarkdownBlockDecoration.quote(depth: depth),
                    .foregroundColor: theme.secondaryColor,
                ],
                range: all
            )
            contentColor = theme.secondaryColor
            if revealed {
                dim(result, marker)
            } else {
                hide(result, marker)
            }
        case .horizontalRule:
            result.addAttribute(.markdownBlockDecoration, value: MarkdownBlockDecoration.horizontalRule, range: all)
            if revealed {
                dim(result, NSRange(location: 0, length: input.contentLength))
            } else {
                hide(result, NSRange(location: 0, length: input.contentLength))
            }
            return
        case .listItem(let item):
            listPrefixEnd = item.contentStart
            listParagraphBase = (theme.lineHeight, 0)
            styleListMarker(result, item: item, input: input)
            if item.isChecked {
                contentColor = theme.secondaryColor
                result.addAttribute(
                    .foregroundColor,
                    value: theme.secondaryColor,
                    range: NSRange(location: item.contentStart, length: input.contentLength - item.contentStart)
                )
            }
        }

        applyInline(
            result,
            spans: line.spans,
            input: input,
            baseSize: baseSize,
            isHeading: isHeading,
            headingLevel: headingLevel,
            contentColor: contentColor
        )

        if let prefixEnd = listPrefixEnd, let base = listParagraphBase {
            let prefix = result.attributedSubstring(from: NSRange(location: 0, length: prefixEnd))
            let indent = ceil(prefix.size().width) + base.indent
            result.addAttribute(
                .paragraphStyle,
                value: theme.paragraphStyle(lineHeight: base.lineHeight, headIndent: indent),
                range: all
            )
        }
    }

    private func styleListMarker(_ result: NSMutableAttributedString, item: MarkdownListItem, input: MarkdownParagraphInput) {
        let markerRevealed: Bool
        if let selection = input.selection {
            markerRevealed = selection.location <= item.contentStart
        } else {
            markerRevealed = false
        }
        let syntax = item.syntaxRange
        if markerRevealed {
            dim(result, syntax)
            if case .ordered = item.marker {
                result.addAttribute(.font, value: theme.numberFont, range: item.markerRange)
            }
            return
        }
        if let checkbox = item.checkboxRange {
            hide(result, NSRange(location: item.markerRange.location, length: checkbox.location - item.markerRange.location))
            hide(result, NSRange(location: checkbox.location + 1, length: 2))
            let attachment = NSTextAttachment()
            let image = CheckboxImages.image(checked: item.isChecked, appearance: input.appearance)
            attachment.image = image
            attachment.bounds = CGRect(x: 0, y: -3, width: image.size.width, height: image.size.height)
            result.replaceCharacters(
                in: NSRange(location: checkbox.location, length: 1),
                with: NSAttributedString(
                    string: String(Character(Unicode.Scalar(UTF16Unit.objectReplacement)!)),
                    attributes: [.attachment: attachment, .font: theme.bodyFont, .kern: 2]
                )
            )
            return
        }
        switch item.marker {
        case .bullet:
            result.replaceCharacters(
                in: item.markerRange,
                with: NSAttributedString(
                    string: "\u{2022}",
                    attributes: [
                        .font: theme.font(size: theme.bodySize, weight: .bold),
                        .foregroundColor: theme.secondaryColor,
                        .kern: 3,
                    ]
                )
            )
        case .ordered:
            result.addAttributes([.font: theme.numberFont, .foregroundColor: theme.secondaryColor], range: item.markerRange)
        }
    }

    private func applyInline(
        _ result: NSMutableAttributedString,
        spans: [MarkdownInlineSpan],
        input: MarkdownParagraphInput,
        baseSize: CGFloat,
        isHeading: Bool,
        headingLevel: Int,
        contentColor: NSColor
    ) {
        guard !spans.isEmpty else { return }
        let revealed = input.selection != nil
        var bold = [Bool](repeating: false, count: input.contentLength)
        var italic = [Bool](repeating: false, count: input.contentLength)
        for span in spans {
            switch span.kind {
            case .strong:
                for index in span.contentRange.location..<NSMaxRange(span.contentRange) { bold[index] = true }
            case .emphasis:
                for index in span.contentRange.location..<NSMaxRange(span.contentRange) { italic[index] = true }
            default:
                break
            }
        }
        applyTraits(result, bold: bold, italic: italic, baseSize: baseSize, isHeading: isHeading)

        var markers: [NSRange] = []
        var codeMarkers: [NSRange] = []
        for span in spans {
            switch span.kind {
            case .strong, .emphasis:
                markers.append(span.leadingMarker)
                markers.append(span.trailingMarker)
            case .strikethrough:
                result.addAttributes(
                    [
                        .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                        .strikethroughColor: theme.secondaryColor,
                        .foregroundColor: theme.secondaryColor,
                    ],
                    range: span.contentRange
                )
                markers.append(span.leadingMarker)
                markers.append(span.trailingMarker)
            case .escape:
                markers.append(span.leadingMarker)
            case .code:
                let codeFont = scaledCodeFont(baseSize: baseSize)
                result.addAttributes([.font: codeFont, .foregroundColor: contentColor], range: span.contentRange)
                result.addAttribute(.markdownInlineBackground, value: MarkdownInlineBackground.code, range: span.range)
                codeMarkers.append(span.leadingMarker)
                codeMarkers.append(span.trailingMarker)
            case .link, .wikilink:
                result.addAttributes(linkAttributes(), range: span.contentRange)
                markers.append(span.leadingMarker)
                markers.append(span.trailingMarker)
            case .math(let source):
                styleInlineMath(result, span: span, source: source, input: input, baseSize: baseSize)
            }
        }
        for marker in markers where marker.length > 0 {
            if revealed {
                dim(result, marker)
            } else {
                hide(result, marker)
            }
        }
        for marker in codeMarkers where marker.length > 0 {
            if revealed {
                result.addAttribute(.font, value: scaledCodeFont(baseSize: baseSize), range: marker)
                dim(result, marker)
            } else {
                hide(result, marker, kern: theme.markerKern)
            }
        }
    }

    private func scaledCodeFont(baseSize: CGFloat) -> NSFont {
        if baseSize == theme.bodySize { return theme.inlineCodeFont }
        return NSFont.monospacedSystemFont(ofSize: (baseSize * 0.9).rounded(), weight: .regular)
    }

    private func linkAttributes() -> [NSAttributedString.Key: Any] {
        [
            .foregroundColor: theme.accentColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .underlineColor: theme.linkUnderlineColor,
        ]
    }

    private func applyTraits(_ result: NSMutableAttributedString, bold: [Bool], italic: [Bool], baseSize: CGFloat, isHeading: Bool) {
        var index = 0
        while index < bold.count {
            guard bold[index] || italic[index] else {
                index += 1
                continue
            }
            let runStart = index
            let runBold = bold[index]
            let runItalic = italic[index]
            while index < bold.count, bold[index] == runBold, italic[index] == runItalic { index += 1 }
            let weight: NSFont.Weight = runBold ? (isHeading ? .bold : .semibold) : (isHeading ? .semibold : .regular)
            result.addAttribute(
                .font,
                value: theme.font(size: baseSize, weight: weight, italic: runItalic),
                range: NSRange(location: runStart, length: index - runStart)
            )
        }
    }

    private func styleInlineMath(
        _ result: NSMutableAttributedString,
        span: MarkdownInlineSpan,
        source: String,
        input: MarkdownParagraphInput,
        baseSize: CGFloat
    ) {
        let isInside: Bool
        if let selection = input.selection {
            if selection.length == 0 {
                isInside = selection.location > span.range.location && selection.location < NSMaxRange(span.range)
            } else {
                isInside = NSIntersectionRange(selection, span.range).length > 0
            }
        } else {
            isInside = false
        }
        if !isInside,
            let formula = formulas.render(
                latex: source,
                fontSize: baseSize * theme.formulaScale,
                display: false,
                color: theme.textColor,
                appearance: input.appearance
            )
        {
            hide(result, NSRange(location: span.range.location + 1, length: span.range.length - 1))
            let attachment = NSTextAttachment()
            attachment.image = formula.image
            attachment.bounds = formula.attachmentBounds
            result.replaceCharacters(
                in: NSRange(location: span.range.location, length: 1),
                with: NSAttributedString(
                    string: String(Character(Unicode.Scalar(UTF16Unit.objectReplacement)!)),
                    attributes: [.attachment: attachment, .font: theme.bodyFont, .kern: 1]
                )
            )
            return
        }
        let failed = !isInside
        result.addAttributes(
            [
                .font: scaledCodeFont(baseSize: baseSize),
                .foregroundColor: failed ? theme.errorColor : theme.secondaryColor,
                .markdownInlineBackground: failed ? MarkdownInlineBackground.error : MarkdownInlineBackground.code,
            ],
            range: span.range
        )
        result.removeAttribute(.underlineStyle, range: span.range)
        dim(result, span.leadingMarker)
        dim(result, span.trailingMarker)
    }
}

enum CheckboxImages {
    private static var cache: [String: NSImage] = [:]

    static func image(checked: Bool, appearance: NSAppearance) -> NSImage {
        let appearanceName = appearance.bestMatch(from: [.darkAqua, .aqua])?.rawValue ?? "aqua"
        let key = "\(checked)-\(appearanceName)"
        if let cached = cache[key] { return cached }
        let side: CGFloat = 16
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { @Sendable rect in
            let box = rect.insetBy(dx: 1, dy: 1)
            let path = NSBezierPath(roundedRect: box, xRadius: 4.5, yRadius: 4.5)
            if checked {
                NSColor.controlAccentColor.setFill()
                path.fill()
                let check = NSBezierPath()
                check.move(to: NSPoint(x: box.minX + box.width * 0.26, y: box.minY + box.height * 0.52))
                check.line(to: NSPoint(x: box.minX + box.width * 0.44, y: box.minY + box.height * 0.32))
                check.line(to: NSPoint(x: box.minX + box.width * 0.75, y: box.minY + box.height * 0.70))
                check.lineWidth = 1.8
                check.lineCapStyle = .round
                check.lineJoinStyle = .round
                NSColor.white.setStroke()
                check.stroke()
            } else {
                let inset = NSBezierPath(roundedRect: box.insetBy(dx: 0.6, dy: 0.6), xRadius: 4, yRadius: 4)
                inset.lineWidth = 1.2
                NSColor.tertiaryLabelColor.setStroke()
                inset.stroke()
            }
            return true
        }
        cache[key] = image
        return image
    }
}
