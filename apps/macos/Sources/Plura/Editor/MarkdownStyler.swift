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
    var table: MarkdownTableRowInput? = nil
    var containerWidth: CGFloat = Metrics.pageWidth
    var images: MarkdownImageStore? = nil
}

struct MarkdownInlineContext {
    let contentLength: Int
    let selection: NSRange?
    let appearance: NSAppearance
    let baseSize: CGFloat
    let isHeading: Bool
    let contentColor: NSColor
    let containerWidth: CGFloat
    let images: MarkdownImageStore?
    let rendersImages: Bool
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
        } else if input.context.isTable, input.table != nil {
            styleTableRow(result, units: units, input: input)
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

    func hide(_ result: NSMutableAttributedString, _ range: NSRange, kern: CGFloat = 0) {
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
        var contentColor = theme.textColor
        var listPrefixEnd: Int?
        var listParagraphBase: (lineHeight: CGFloat, indent: CGFloat)?
        var contentIndent: CGFloat = 0

        switch line.block {
        case .blank, .paragraph, .code, .codeFence, .math:
            break
        case .heading(let level, let marker):
            isHeading = true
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
            contentIndent = indent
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
            contentIndent = ceil(result.attributedSubstring(from: NSRange(location: 0, length: item.contentStart)).size().width)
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
            context: MarkdownInlineContext(
                contentLength: input.contentLength,
                selection: input.selection,
                appearance: input.appearance,
                baseSize: baseSize,
                isHeading: isHeading,
                contentColor: contentColor,
                containerWidth: input.containerWidth - contentIndent,
                images: input.images,
                rendersImages: true
            )
        )
        if !revealed, case .paragraph = line.block, line.spans.count == 1, let image = line.spans.first, image.image != nil {
            let trimmed = MarkdownStructure.trimmedBounds(units: units, start: 0, end: input.contentLength)
            if image.range.location == trimmed.lowerBound, NSMaxRange(image.range) == trimmed.upperBound {
                result.addAttribute(
                    .paragraphStyle,
                    value: theme.paragraphStyle(lineHeight: theme.lineHeight, spacingBefore: theme.imageSpacing, spacingAfter: theme.imageSpacing),
                    range: all
                )
            }
        }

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

    func applyInline(_ result: NSMutableAttributedString, spans: [MarkdownInlineSpan], context: MarkdownInlineContext) {
        guard !spans.isEmpty else { return }
        let revealed = context.selection != nil
        let baseSize = context.baseSize
        let contentColor = context.contentColor
        var bold = [Bool](repeating: false, count: context.contentLength)
        var italic = [Bool](repeating: false, count: context.contentLength)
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
        applyTraits(result, bold: bold, italic: italic, baseSize: baseSize, isHeading: context.isHeading)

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
                styleInlineMath(result, span: span, source: source, context: context)
            case .image(let reference):
                if revealed {
                    markers.append(span.leadingMarker)
                    markers.append(span.trailingMarker)
                } else {
                    styleImage(result, span: span, reference: reference, context: context)
                }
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

    func scaledCodeFont(baseSize: CGFloat) -> NSFont {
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

    private func styleImage(
        _ result: NSMutableAttributedString,
        span: MarkdownInlineSpan,
        reference: MarkdownImageReference,
        context: MarkdownInlineContext
    ) {
        let label = reference.isRemote ? reference.displayName : (reference.alt.isEmpty ? MarkdownImagePath.fileName(of: reference) : reference.alt)
        var image: NSImage
        var isPlaceholder = true
        if reference.isRemote {
            image = MarkdownImagePlaceholder.image(label: label, style: .remote, appearance: context.appearance)
        } else if !context.rendersImages || context.images == nil {
            image = MarkdownImagePlaceholder.image(label: label, style: context.rendersImages ? .missing : .loading, appearance: context.appearance)
        } else {
            switch context.images?.state(for: reference, maxWidth: context.containerWidth - 2) ?? .missing {
            case .ready(let loaded):
                image = loaded
                isPlaceholder = false
            case .loading:
                image = MarkdownImagePlaceholder.image(label: label, style: .loading, appearance: context.appearance)
            case .missing:
                image = MarkdownImagePlaceholder.image(label: label, style: .missing, appearance: context.appearance)
            }
        }
        hide(result, NSRange(location: span.range.location + 1, length: span.range.length - 1))
        let attachment = NSTextAttachment()
        attachment.image = image
        let font = theme.bodyFont
        let y = isPlaceholder ? ((font.capHeight - image.size.height) / 2).rounded() : font.descender.rounded()
        attachment.bounds = CGRect(x: 0, y: y, width: image.size.width, height: image.size.height)
        result.replaceCharacters(
            in: NSRange(location: span.range.location, length: 1),
            with: NSAttributedString(
                string: String(Character(Unicode.Scalar(UTF16Unit.objectReplacement)!)),
                attributes: [.attachment: attachment, .font: font, .kern: 2]
            )
        )
    }

    private func styleInlineMath(
        _ result: NSMutableAttributedString,
        span: MarkdownInlineSpan,
        source: String,
        context: MarkdownInlineContext
    ) {
        let baseSize = context.baseSize
        let isInside: Bool
        if let selection = context.selection {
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
                appearance: context.appearance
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
