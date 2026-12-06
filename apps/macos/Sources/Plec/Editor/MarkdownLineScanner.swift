import Foundation

nonisolated enum MarkdownLineScanner {
    static func scan(_ line: String, context: MarkdownLineContext = .text) -> MarkdownLine {
        let units = Array(line.utf16)
        return scan(units: units, start: 0, end: units.count, context: context)
    }

    static func scan(units: [UInt16], start: Int, end: Int, context: MarkdownLineContext) -> MarkdownLine {
        switch context {
        case .codeContent:
            return MarkdownLine(block: .code, spans: [])
        case .codeFenceOpen:
            return MarkdownLine(block: .codeFence(infoRange: fenceInfoRange(units: units, start: start, end: end)), spans: [])
        case .codeFenceClose:
            return MarkdownLine(block: .codeFence(infoRange: nil), spans: [])
        case .mathOpen, .mathContent, .mathClose, .mathSingleLine:
            return MarkdownLine(block: .math, spans: [])
        case .tableDelimiter:
            return MarkdownLine(block: .paragraph, spans: [])
        case .tableHeader, .tableRow:
            return MarkdownLine(block: .paragraph, spans: MarkdownInlineScanner.scan(units: units, start: start, end: end))
        case .text:
            let block = scanBlock(units: units, start: start, end: end)
            let inlineStart: Int
            switch block {
            case .blank, .horizontalRule, .code, .codeFence, .math:
                return MarkdownLine(block: block, spans: [])
            case .heading(_, let marker), .quote(let marker):
                inlineStart = NSMaxRange(marker)
            case .listItem(let item):
                inlineStart = item.contentStart
            case .paragraph:
                inlineStart = start
            }
            return MarkdownLine(block: block, spans: MarkdownInlineScanner.scan(units: units, start: inlineStart, end: end))
        }
    }

    static func scanBlock(units: [UInt16], start: Int, end: Int) -> MarkdownBlock {
        var index = start
        while index < end, UTF16Unit.isSpaceOrTab(units[index]) { index += 1 }
        if index == end { return .blank }
        let indentEnd = index
        let leadingSpacesOnly = (start..<indentEnd).allSatisfy { units[$0] == UTF16Unit.space } && indentEnd - start <= 3
        if leadingSpacesOnly, let heading = scanHeading(units: units, start: start, from: indentEnd, end: end) {
            return heading
        }
        if isHorizontalRule(units: units, from: indentEnd, end: end) {
            return .horizontalRule
        }
        if leadingSpacesOnly, units[indentEnd] == UTF16Unit.greaterThan {
            return .quote(markerRange: quoteMarker(units: units, start: start, from: indentEnd, end: end))
        }
        if let item = scanListItem(units: units, start: start, indentEnd: indentEnd, end: end) {
            return .listItem(item)
        }
        return .paragraph
    }

    static func scanListItem(units: [UInt16], start: Int, indentEnd: Int, end: Int) -> MarkdownListItem? {
        var index = indentEnd
        let marker: MarkdownListMarker
        let unit = units[index]
        if unit == UTF16Unit.minus || unit == UTF16Unit.asterisk || unit == UTF16Unit.plus {
            marker = .bullet
            index += 1
        } else if UTF16Unit.isDigit(unit) {
            var digitsEnd = index
            while digitsEnd < end, UTF16Unit.isDigit(units[digitsEnd]), digitsEnd - index < 9 { digitsEnd += 1 }
            guard digitsEnd < end, units[digitsEnd] == UTF16Unit.period || units[digitsEnd] == UTF16Unit.closeParenthesis else {
                return nil
            }
            let number = Int(MarkdownInlineScanner.text(units, index..<digitsEnd)) ?? 1
            marker = .ordered(number: number, delimiter: units[digitsEnd])
            index = digitsEnd + 1
        } else {
            return nil
        }
        let markerRange = NSRange(location: indentEnd, length: index - indentEnd)
        guard index == end || UTF16Unit.isSpaceOrTab(units[index]) else { return nil }
        if index < end { index += 1 }
        var checkboxRange: NSRange?
        var isChecked = false
        if index + 3 <= end, units[index] == UTF16Unit.openBracket, units[index + 2] == UTF16Unit.closeBracket {
            let mark = units[index + 1]
            let isBox = mark == UTF16Unit.space || mark == UTF16Unit.lowercaseX || mark == UTF16Unit.uppercaseX
            if isBox, index + 3 == end || UTF16Unit.isSpaceOrTab(units[index + 3]) {
                checkboxRange = NSRange(location: index, length: 3)
                isChecked = mark != UTF16Unit.space
                index += 3
                if index < end { index += 1 }
            }
        }
        return MarkdownListItem(
            indentRange: NSRange(location: start, length: indentEnd - start),
            markerRange: markerRange,
            marker: marker,
            checkboxRange: checkboxRange,
            isChecked: isChecked,
            contentStart: index,
            lineEnd: end
        )
    }

    private static func scanHeading(units: [UInt16], start: Int, from index: Int, end: Int) -> MarkdownBlock? {
        var hashesEnd = index
        while hashesEnd < end, units[hashesEnd] == UTF16Unit.hash { hashesEnd += 1 }
        let level = hashesEnd - index
        guard (1...6).contains(level) else { return nil }
        guard hashesEnd == end || UTF16Unit.isSpaceOrTab(units[hashesEnd]) else { return nil }
        var contentStart = hashesEnd
        while contentStart < end, UTF16Unit.isSpaceOrTab(units[contentStart]) { contentStart += 1 }
        return .heading(level: level, markerRange: NSRange(location: start, length: contentStart - start))
    }

    private static func isHorizontalRule(units: [UInt16], from index: Int, end: Int) -> Bool {
        let unit = units[index]
        guard unit == UTF16Unit.minus || unit == UTF16Unit.asterisk || unit == UTF16Unit.underscore else { return false }
        var count = 0
        for position in index..<end {
            if units[position] == unit {
                count += 1
            } else if !UTF16Unit.isSpaceOrTab(units[position]) {
                return false
            }
        }
        return count >= 3
    }

    private static func quoteMarker(units: [UInt16], start: Int, from index: Int, end: Int) -> NSRange {
        var cursor = index
        while cursor < end, units[cursor] == UTF16Unit.greaterThan {
            cursor += 1
            if cursor < end, UTF16Unit.isSpaceOrTab(units[cursor]) { cursor += 1 }
            var lookahead = cursor
            while lookahead < end, units[lookahead] == UTF16Unit.space, lookahead - cursor < 3 { lookahead += 1 }
            if lookahead < end, units[lookahead] == UTF16Unit.greaterThan {
                cursor = lookahead
            }
        }
        return NSRange(location: start, length: cursor - start)
    }

    private static func fenceInfoRange(units: [UInt16], start: Int, end: Int) -> NSRange? {
        var index = start
        while index < end, UTF16Unit.isSpaceOrTab(units[index]) { index += 1 }
        guard index < end else { return nil }
        let fence = units[index]
        while index < end, units[index] == fence { index += 1 }
        let trimmed = MarkdownStructure.trimmedBounds(units: units, start: index, end: end)
        guard !trimmed.isEmpty else { return nil }
        return NSRange(location: trimmed.lowerBound, length: trimmed.count)
    }
}
