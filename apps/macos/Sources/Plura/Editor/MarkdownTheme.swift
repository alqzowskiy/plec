import AppKit

extension NSAttributedString.Key {
    nonisolated static let markdownBlockDecoration = NSAttributedString.Key("PluraMarkdownBlockDecoration")
    nonisolated static let markdownInlineBackground = NSAttributedString.Key("PluraMarkdownInlineBackground")
    nonisolated static let markdownTableRow = NSAttributedString.Key("PluraMarkdownTableRow")
}

nonisolated enum MarkdownBlockDecoration: Equatable, Sendable {
    case codeBlock(isFirst: Bool, isLast: Bool)
    case quote(depth: Int)
    case horizontalRule
}

nonisolated enum MarkdownInlineBackground: Equatable, Sendable {
    case code
    case error
}

nonisolated enum MarkdownPalette {
    static let codeCornerRadius: CGFloat = 8
    static let inlineCodeCornerRadius: CGFloat = 4
    static let quoteIndent: CGFloat = 18
    static let inlineCodeSize: CGFloat = 13.5
    static let ruleColor = NSColor.separatorColor
    static let quoteBarColor = dynamicColor(light: NSColor(white: 0, alpha: 0.14), dark: NSColor(white: 1, alpha: 0.2))
    static let codeBlockBackground = dynamicColor(light: NSColor(white: 0, alpha: 0.04), dark: NSColor(white: 1, alpha: 0.06))
    static let inlineCodeBackground = dynamicColor(light: NSColor(white: 0, alpha: 0.06), dark: NSColor(white: 1, alpha: 0.09))
    static let tableCornerRadius: CGFloat = 8
    static let tableBorder = dynamicColor(light: NSColor(white: 0, alpha: 0.11), dark: NSColor(white: 1, alpha: 0.13))
    static let tableHeaderBackground = dynamicColor(light: NSColor(white: 0, alpha: 0.028), dark: NSColor(white: 1, alpha: 0.045))
    static let errorBackground = dynamicColor(
        light: NSColor.systemRed.withAlphaComponent(0.06),
        dark: NSColor.systemRed.withAlphaComponent(0.12)
    )

    static func dynamicColor(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }
}

final class MarkdownTheme {
    static let shared = MarkdownTheme()

    let bodySize: CGFloat = 15
    let lineHeight: CGFloat = 24
    let codeSize: CGFloat = 13
    let codeLineHeight: CGFloat = 20
    let inlineCodeSize: CGFloat = MarkdownPalette.inlineCodeSize
    let formulaScale: CGFloat = 1.12
    let blockPadding: CGFloat = 14
    let quoteIndent: CGFloat = MarkdownPalette.quoteIndent
    let tabInterval: CGFloat = 26
    let markerKern: CGFloat = 3
    let tableCellLineHeight: CGFloat = 22
    let tableCellPaddingX: CGFloat = 12
    let tableCellPaddingY: CGFloat = 7
    let tableMinimumColumnWidth: CGFloat = 56
    let tableMargin: CGFloat = 8
    let minimumTableSourceSize: CGFloat = 10.5
    let imageSpacing: CGFloat = 6

    let bodyFont: NSFont
    let codeFont: NSFont
    let inlineCodeFont: NSFont
    let fenceFont: NSFont
    let hiddenFont: NSFont
    let numberFont: NSFont

    let textColor = NSColor.labelColor
    let secondaryColor = NSColor.secondaryLabelColor
    let markerColor = NSColor.tertiaryLabelColor
    let accentColor = NSColor.controlAccentColor
    let linkUnderlineColor = NSColor.controlAccentColor.withAlphaComponent(0.35)
    let errorColor = NSColor.systemRed.withAlphaComponent(0.7)

    private var fontCache: [FontKey: NSFont] = [:]
    private var paragraphCache: [ParagraphKey: NSParagraphStyle] = [:]

    private init() {
        bodyFont = NSFont.systemFont(ofSize: bodySize)
        codeFont = NSFont.monospacedSystemFont(ofSize: codeSize, weight: .regular)
        inlineCodeFont = NSFont.monospacedSystemFont(ofSize: inlineCodeSize, weight: .regular)
        fenceFont = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .medium)
        hiddenFont = NSFont.systemFont(ofSize: 0.01)
        numberFont = NSFont.monospacedDigitSystemFont(ofSize: bodySize, weight: .regular)
    }

    func headingSize(level: Int) -> CGFloat {
        switch level {
        case 1: 26
        case 2: 21
        case 3: 18
        case 4: 16
        default: bodySize
        }
    }

    func headingLineHeight(level: Int) -> CGFloat {
        switch level {
        case 1: 34
        case 2: 29
        case 3: 26
        default: lineHeight
        }
    }

    func headingSpacingBefore(level: Int) -> CGFloat {
        switch level {
        case 1: 10
        case 2: 8
        case 3: 6
        default: 4
        }
    }

    func font(size: CGFloat, weight: NSFont.Weight, italic: Bool = false) -> NSFont {
        let key = FontKey(size: size, weight: weight.rawValue, italic: italic)
        if let cached = fontCache[key] { return cached }
        var font = NSFont.systemFont(ofSize: size, weight: weight)
        if italic {
            let descriptor = font.fontDescriptor.withSymbolicTraits(.italic)
            font = NSFont(descriptor: descriptor, size: size) ?? font
        }
        fontCache[key] = font
        return font
    }

    func paragraphStyle(
        lineHeight: CGFloat,
        headIndent: CGFloat = 0,
        firstLineHeadIndent: CGFloat = 0,
        tailIndent: CGFloat = 0,
        spacingBefore: CGFloat = 0,
        spacingAfter: CGFloat = 0,
        alignment: NSTextAlignment = .natural,
        collapsed: Bool = false
    ) -> NSParagraphStyle {
        let key = ParagraphKey(
            lineHeight: lineHeight,
            headIndent: headIndent,
            firstLineHeadIndent: firstLineHeadIndent,
            tailIndent: tailIndent,
            spacingBefore: spacingBefore,
            spacingAfter: spacingAfter,
            alignment: alignment.rawValue,
            collapsed: collapsed
        )
        if let cached = paragraphCache[key] { return cached }
        let style = NSMutableParagraphStyle()
        if collapsed {
            style.minimumLineHeight = 0.01
            style.maximumLineHeight = 0.01
        } else {
            style.minimumLineHeight = lineHeight
        }
        style.headIndent = headIndent
        style.firstLineHeadIndent = firstLineHeadIndent
        style.tailIndent = tailIndent
        style.paragraphSpacingBefore = spacingBefore
        style.paragraphSpacing = spacingAfter
        style.alignment = alignment
        style.defaultTabInterval = tabInterval
        style.tabStops = []
        style.lineBreakMode = .byWordWrapping
        paragraphCache[key] = style
        return style
    }

    var bodyParagraphStyle: NSParagraphStyle {
        paragraphStyle(lineHeight: lineHeight)
    }

    var typingAttributes: [NSAttributedString.Key: Any] {
        [
            .font: bodyFont,
            .foregroundColor: textColor,
            .paragraphStyle: bodyParagraphStyle,
        ]
    }

    private struct FontKey: Hashable {
        let size: CGFloat
        let weight: CGFloat
        let italic: Bool
    }

    private struct ParagraphKey: Hashable {
        let lineHeight: CGFloat
        let headIndent: CGFloat
        let firstLineHeadIndent: CGFloat
        let tailIndent: CGFloat
        let spacingBefore: CGFloat
        let spacingAfter: CGFloat
        let alignment: Int
        let collapsed: Bool
    }
}
