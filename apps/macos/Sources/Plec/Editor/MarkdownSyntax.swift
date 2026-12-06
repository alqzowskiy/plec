import Foundation

nonisolated enum MarkdownLineContext: Equatable, Sendable {
    case text
    case codeFenceOpen
    case codeContent
    case codeFenceClose
    case mathOpen
    case mathContent
    case mathClose
    case mathSingleLine
    case tableHeader
    case tableDelimiter
    case tableRow

    var isCode: Bool {
        switch self {
        case .codeFenceOpen, .codeContent, .codeFenceClose: true
        default: false
        }
    }

    var isMath: Bool {
        switch self {
        case .mathOpen, .mathContent, .mathClose, .mathSingleLine: true
        default: false
        }
    }

    var isTable: Bool {
        switch self {
        case .tableHeader, .tableDelimiter, .tableRow: true
        default: false
        }
    }

    var allowsInlineMarkup: Bool {
        self == .text || self == .tableHeader || self == .tableRow
    }
}

nonisolated struct MarkdownImageReference: Hashable, Sendable {
    let source: String
    let alt: String
    let width: CGFloat?
    let isEmbed: Bool

    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tif", "tiff", "bmp", "avif"]

    static func isImagePath(_ path: String) -> Bool {
        let name = path.split(separator: "/").last.map(String.init) ?? path
        guard let dot = name.lastIndex(of: ".") else { return false }
        return imageExtensions.contains(name[name.index(after: dot)...].lowercased())
    }

    static func widthHint(_ text: String) -> CGFloat? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let widthPart = trimmed.split(separator: "x", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? trimmed
        guard !widthPart.isEmpty, widthPart.allSatisfy(\.isASCIIDigit), let value = Int(widthPart), value > 0 else { return nil }
        return CGFloat(min(value, 10_000))
    }

    static func embed(inner: String) -> MarkdownImageReference? {
        let parts = inner.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        var path = parts.first ?? inner
        if path.hasSuffix("\\") { path.removeLast() }
        path = path.trimmingCharacters(in: .whitespaces)
        guard isImagePath(path) else { return nil }
        let hint = parts.count > 1 ? parts[1] : ""
        let width = widthHint(hint)
        let alt = width == nil ? hint.trimmingCharacters(in: .whitespaces) : ""
        return MarkdownImageReference(source: path, alt: alt, width: width, isEmbed: true)
    }

    static func markdown(alt rawAlt: String, destination: String) -> MarkdownImageReference {
        var alt = rawAlt
        var width: CGFloat?
        if let pipe = rawAlt.lastIndex(of: "|"), let hint = widthHint(String(rawAlt[rawAlt.index(after: pipe)...])) {
            width = hint
            alt = String(rawAlt[..<pipe])
        }
        return MarkdownImageReference(source: destination, alt: alt.trimmingCharacters(in: .whitespaces), width: width, isEmbed: false)
    }

    var isRemote: Bool {
        guard !isEmbed, let colon = source.firstIndex(of: ":") else { return false }
        let scheme = source[..<colon].lowercased()
        guard scheme.count > 1, scheme.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == "." }) else { return false }
        return scheme != "file"
    }

    var displayName: String {
        if !alt.isEmpty { return alt }
        let withoutQuery = source.split(separator: "?", maxSplits: 1).first.map(String.init) ?? source
        let last = withoutQuery.split(separator: "/").last.map(String.init) ?? source
        return last.removingPercentEncoding ?? last
    }
}

private extension Character {
    nonisolated var isASCIIDigit: Bool {
        isASCII && isNumber
    }
}

nonisolated enum MarkdownListMarker: Equatable, Sendable {
    case bullet
    case ordered(number: Int, delimiter: UInt16)
}

nonisolated struct MarkdownListItem: Equatable, Sendable {
    let indentRange: NSRange
    let markerRange: NSRange
    let marker: MarkdownListMarker
    let checkboxRange: NSRange?
    let isChecked: Bool
    let contentStart: Int
    let lineEnd: Int

    var isTask: Bool { checkboxRange != nil }
    var isEmpty: Bool { contentStart >= lineEnd }
    var syntaxRange: NSRange { NSRange(location: markerRange.location, length: contentStart - markerRange.location) }
}

nonisolated enum MarkdownBlock: Equatable, Sendable {
    case blank
    case paragraph
    case heading(level: Int, markerRange: NSRange)
    case listItem(MarkdownListItem)
    case quote(markerRange: NSRange)
    case horizontalRule
    case code
    case codeFence(infoRange: NSRange?)
    case math
}

nonisolated enum MarkdownInlineKind: Hashable, Sendable {
    case strong
    case emphasis
    case strikethrough
    case code
    case link(destination: String)
    case wikilink(target: String, isEmbed: Bool)
    case math(source: String)
    case escape
    case image(MarkdownImageReference)
}

nonisolated struct MarkdownInlineSpan: Equatable, Sendable {
    let kind: MarkdownInlineKind
    let range: NSRange
    let contentRange: NSRange

    var leadingMarker: NSRange {
        NSRange(location: range.location, length: contentRange.location - range.location)
    }

    var trailingMarker: NSRange {
        NSRange(location: NSMaxRange(contentRange), length: NSMaxRange(range) - NSMaxRange(contentRange))
    }

    var isMath: Bool {
        if case .math = kind { return true }
        return false
    }

    var image: MarkdownImageReference? {
        if case .image(let reference) = kind { return reference }
        return nil
    }
}

nonisolated struct MarkdownLine: Equatable, Sendable {
    let block: MarkdownBlock
    let spans: [MarkdownInlineSpan]
}

nonisolated enum UTF16Unit {
    static let newline: UInt16 = 0x0A
    static let carriageReturn: UInt16 = 0x0D
    static let space: UInt16 = 0x20
    static let tab: UInt16 = 0x09
    static let hash: UInt16 = 0x23
    static let dollar: UInt16 = 0x24
    static let asterisk: UInt16 = 0x2A
    static let plus: UInt16 = 0x2B
    static let minus: UInt16 = 0x2D
    static let period: UInt16 = 0x2E
    static let zero: UInt16 = 0x30
    static let nine: UInt16 = 0x39
    static let greaterThan: UInt16 = 0x3E
    static let openBracket: UInt16 = 0x5B
    static let backslash: UInt16 = 0x5C
    static let closeBracket: UInt16 = 0x5D
    static let underscore: UInt16 = 0x5F
    static let backtick: UInt16 = 0x60
    static let tilde: UInt16 = 0x7E
    static let exclamation: UInt16 = 0x21
    static let openParenthesis: UInt16 = 0x28
    static let closeParenthesis: UInt16 = 0x29
    static let pipe: UInt16 = 0x7C
    static let lowercaseX: UInt16 = 0x78
    static let uppercaseX: UInt16 = 0x58
    static let objectReplacement: UInt16 = 0xFFFC
    static let bullet: UInt16 = 0x2022

    static func isLineBreak(_ unit: UInt16) -> Bool {
        unit == newline || unit == carriageReturn
    }

    static func isSpaceOrTab(_ unit: UInt16) -> Bool {
        unit == space || unit == tab
    }

    static func isDigit(_ unit: UInt16) -> Bool {
        unit >= zero && unit <= nine
    }

    static func isAlphanumeric(_ unit: UInt16) -> Bool {
        if unit < 0x80 {
            return isDigit(unit) || (0x41...0x5A).contains(unit) || (0x61...0x7A).contains(unit)
        }
        guard let scalar = Unicode.Scalar(unit) else { return true }
        return scalar.properties.isAlphabetic || scalar.properties.numericType != nil
    }

    static func isWhitespace(_ unit: UInt16) -> Bool {
        if unit < 0x80 {
            return unit == space || unit == tab || unit == newline || unit == carriageReturn || unit == 0x0B || unit == 0x0C
        }
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return scalar.properties.isWhitespace
    }

    static func isPunctuation(_ unit: UInt16) -> Bool {
        if unit < 0x80 {
            return (0x21...0x2F).contains(unit) || (0x3A...0x40).contains(unit)
                || (0x5B...0x60).contains(unit) || (0x7B...0x7E).contains(unit)
        }
        guard let scalar = Unicode.Scalar(unit) else { return false }
        switch scalar.properties.generalCategory {
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
            .initialPunctuation, .finalPunctuation, .otherPunctuation,
            .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol:
            return true
        default:
            return false
        }
    }

    static func isASCIIPunctuation(_ unit: UInt16) -> Bool {
        unit < 0x80 && isPunctuation(unit)
    }
}
