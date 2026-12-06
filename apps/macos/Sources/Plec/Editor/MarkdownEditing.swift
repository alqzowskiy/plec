import Foundation

nonisolated struct MarkdownTextEdit: Equatable, Sendable {
    let range: NSRange
    let replacement: String
    let selection: NSRange

    func applied(to text: String) -> String {
        let mutable = NSMutableString(string: text)
        mutable.replaceCharacters(in: range, with: replacement)
        return mutable as String
    }
}

nonisolated enum EmphasisStyle: Sendable {
    case strong
    case emphasis

    var marker: String {
        switch self {
        case .strong: "**"
        case .emphasis: "*"
        }
    }

    func matches(_ kind: MarkdownInlineKind) -> Bool {
        switch (self, kind) {
        case (.strong, .strong), (.emphasis, .emphasis): true
        default: false
        }
    }
}

nonisolated enum MarkdownEditing {
    static let indentUnit = "\t"
    static let spacesPerIndent = 4

    static func lineContentRange(in text: NSString, at location: Int) -> NSRange {
        var start = 0
        var end = 0
        var contentsEnd = 0
        text.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
        return NSRange(location: start, length: contentsEnd - start)
    }

    static func units(of text: NSString, in range: NSRange) -> [UInt16] {
        var buffer = [UInt16](repeating: 0, count: range.length)
        text.getCharacters(&buffer, range: range)
        return buffer
    }

    static func continueBlock(in text: NSString, selection: NSRange, context: MarkdownLineContext = .text) -> MarkdownTextEdit? {
        guard context == .text, selection.length == 0 else { return nil }
        let line = lineContentRange(in: text, at: selection.location)
        let lineUnits = units(of: text, in: line)
        let caret = selection.location - line.location
        switch MarkdownLineScanner.scanBlock(units: lineUnits, start: 0, end: lineUnits.count) {
        case .listItem(let item):
            guard caret >= item.contentStart else { return nil }
            let contentIsBlank = (item.contentStart..<lineUnits.count).allSatisfy { UTF16Unit.isWhitespace(lineUnits[$0]) }
            if contentIsBlank {
                if item.indentRange.length > 0, let outdented = outdentedLine(lineUnits) {
                    let replacement = String(decoding: outdented, as: UTF16.self)
                    return MarkdownTextEdit(
                        range: line,
                        replacement: replacement,
                        selection: NSRange(location: line.location + (replacement as NSString).length, length: 0)
                    )
                }
                return MarkdownTextEdit(range: line, replacement: "", selection: NSRange(location: line.location, length: 0))
            }
            let indent = String(decoding: lineUnits[0..<item.indentRange.length], as: UTF16.self)
            var insertion = "\n" + indent + nextMarker(after: item, units: lineUnits) + " "
            if item.isTask { insertion += "[ ] " }
            return MarkdownTextEdit(
                range: selection,
                replacement: insertion,
                selection: NSRange(location: selection.location + (insertion as NSString).length, length: 0)
            )
        case .quote(let marker):
            guard caret >= NSMaxRange(marker) else { return nil }
            let contentIsBlank = (NSMaxRange(marker)..<lineUnits.count).allSatisfy { UTF16Unit.isWhitespace(lineUnits[$0]) }
            if contentIsBlank {
                return MarkdownTextEdit(range: line, replacement: "", selection: NSRange(location: line.location, length: 0))
            }
            var markerText = String(decoding: lineUnits[0..<NSMaxRange(marker)], as: UTF16.self)
            if !markerText.hasSuffix(" ") { markerText += " " }
            let insertion = "\n" + markerText
            return MarkdownTextEdit(
                range: selection,
                replacement: insertion,
                selection: NSRange(location: selection.location + (insertion as NSString).length, length: 0)
            )
        default:
            return nil
        }
    }

    static func nextMarker(after item: MarkdownListItem, units: [UInt16]) -> String {
        switch item.marker {
        case .bullet:
            return String(decoding: [units[item.markerRange.location]], as: UTF16.self)
        case .ordered(let number, let delimiter):
            return String(number + 1) + String(decoding: [delimiter], as: UTF16.self)
        }
    }

    static func outdentedLine(_ line: [UInt16]) -> [UInt16]? {
        guard let first = line.first else { return nil }
        if first == UTF16Unit.tab {
            return Array(line.dropFirst())
        }
        var spaces = 0
        while spaces < line.count, spaces < spacesPerIndent, line[spaces] == UTF16Unit.space { spaces += 1 }
        guard spaces > 0 else { return nil }
        return Array(line.dropFirst(spaces))
    }

    static func indentLists(in text: NSString, selection: NSRange, outdent: Bool) -> MarkdownTextEdit? {
        let firstLine = lineContentRange(in: text, at: selection.location)
        var lastLocation = NSMaxRange(selection)
        if selection.length > 0, lastLocation > firstLine.location {
            let lastLine = lineContentRange(in: text, at: lastLocation)
            if lastLine.location == lastLocation, lastLocation > selection.location { lastLocation -= 1 }
        }
        let lastLine = lineContentRange(in: text, at: max(lastLocation, selection.location))
        let block = NSRange(location: firstLine.location, length: NSMaxRange(lastLine) - firstLine.location)
        let lines = text.substring(with: block).components(separatedBy: "\n")
        var anyList = false
        var newLines: [String] = []
        var adjustments: [(lineStart: Int, delta: Int)] = []
        var cursor = block.location
        for line in lines {
            let lineUnits = Array(line.utf16)
            let isList: Bool
            if case .listItem = MarkdownLineScanner.scanBlock(units: lineUnits, start: 0, end: lineUnits.count) {
                isList = true
            } else {
                isList = false
            }
            anyList = anyList || isList
            var updated = line
            if isList {
                if outdent {
                    if let outdented = outdentedLine(lineUnits) {
                        updated = String(decoding: outdented, as: UTF16.self)
                    }
                } else {
                    updated = indentUnit + line
                }
            }
            let delta = (updated as NSString).length - lineUnits.count
            if delta != 0 { adjustments.append((cursor, delta)) }
            newLines.append(updated)
            cursor += lineUnits.count + 1
        }
        guard anyList else { return nil }
        func map(_ position: Int) -> Int {
            var result = position
            for adjustment in adjustments where position >= adjustment.lineStart {
                if adjustment.delta > 0 {
                    result += adjustment.delta
                } else {
                    let removedEnd = adjustment.lineStart - adjustment.delta
                    result += position >= removedEnd ? adjustment.delta : adjustment.lineStart - position
                }
            }
            return result
        }
        let newStart = map(selection.location)
        let newEnd = map(NSMaxRange(selection))
        return MarkdownTextEdit(
            range: block,
            replacement: newLines.joined(separator: "\n"),
            selection: NSRange(location: newStart, length: max(0, newEnd - newStart))
        )
    }

    static func toggleTask(in text: NSString, lineLocation: Int, selection: NSRange) -> MarkdownTextEdit? {
        let line = lineContentRange(in: text, at: lineLocation)
        let lineUnits = units(of: text, in: line)
        guard case .listItem(let item) = MarkdownLineScanner.scanBlock(units: lineUnits, start: 0, end: lineUnits.count),
            let checkbox = item.checkboxRange
        else { return nil }
        return MarkdownTextEdit(
            range: NSRange(location: line.location + checkbox.location + 1, length: 1),
            replacement: item.isChecked ? " " : "x",
            selection: selection
        )
    }

    static func toggleEmphasis(_ style: EmphasisStyle, in text: NSString, selection: NSRange) -> MarkdownTextEdit {
        let marker = style.marker
        let markerLength = (marker as NSString).length
        let line = lineContentRange(in: text, at: selection.location)
        let lineUnits = units(of: text, in: line)
        let spans = MarkdownLineScanner.scan(units: lineUnits, start: 0, end: lineUnits.count, context: .text).spans
            .filter { style.matches($0.kind) }
            .map { span in
                (
                    range: NSRange(location: span.range.location + line.location, length: span.range.length),
                    content: NSRange(location: span.contentRange.location + line.location, length: span.contentRange.length)
                )
            }
        if selection.length > 0 {
            if let span = spans.first(where: { $0.range == selection || $0.content == selection }) {
                let content = text.substring(with: span.content)
                return MarkdownTextEdit(
                    range: span.range,
                    replacement: content,
                    selection: NSRange(location: span.range.location, length: span.content.length)
                )
            }
            let selected = text.substring(with: selection)
            return MarkdownTextEdit(
                range: selection,
                replacement: marker + selected + marker,
                selection: NSRange(location: selection.location + markerLength, length: selection.length)
            )
        }
        let caret = selection.location
        if let span = spans.first(where: { caret >= $0.content.location && caret <= NSMaxRange($0.content) }) {
            let content = text.substring(with: span.content)
            return MarkdownTextEdit(
                range: span.range,
                replacement: content,
                selection: NSRange(location: caret - (span.content.location - span.range.location), length: 0)
            )
        }
        if caret >= markerLength, caret + markerLength <= text.length,
            text.substring(with: NSRange(location: caret - markerLength, length: markerLength)) == marker,
            text.substring(with: NSRange(location: caret, length: markerLength)) == marker
        {
            return MarkdownTextEdit(
                range: NSRange(location: caret - markerLength, length: markerLength * 2),
                replacement: "",
                selection: NSRange(location: caret - markerLength, length: 0)
            )
        }
        return MarkdownTextEdit(
            range: selection,
            replacement: marker + marker,
            selection: NSRange(location: caret + markerLength, length: 0)
        )
    }
}

nonisolated struct WikilinkQuery: Equatable, Sendable {
    let anchor: Int
    let replaceRange: NSRange
    let query: String
}

nonisolated enum WikilinkCompletion {
    static let maximumQueryLength = 120

    static func query(in text: NSString, caret: Int, context: MarkdownLineContext = .text) -> WikilinkQuery? {
        guard context.allowsInlineMarkup, caret <= text.length else { return nil }
        let line = MarkdownEditing.lineContentRange(in: text, at: caret)
        let lineUnits = MarkdownEditing.units(of: text, in: line)
        let local = caret - line.location
        var probe = local - 1
        var openAt: Int?
        while probe >= 1 {
            let unit = lineUnits[probe]
            let previous = lineUnits[probe - 1]
            if unit == UTF16Unit.openBracket, previous == UTF16Unit.openBracket {
                openAt = probe - 1
                break
            }
            if unit == UTF16Unit.closeBracket || unit == UTF16Unit.pipe || unit == UTF16Unit.hash
                || unit == UTF16Unit.openBracket
            {
                return nil
            }
            if local - probe > maximumQueryLength { return nil }
            probe -= 1
        }
        guard let open = openAt else { return nil }
        let codeSpans = MarkdownInlineScanner.scan(units: lineUnits, start: 0, end: lineUnits.count).filter { $0.kind == .code }
        if codeSpans.contains(where: { NSLocationInRange(open, $0.range) }) { return nil }
        let queryText = String(decoding: lineUnits[(open + 2)..<local], as: UTF16.self)
        var closing = 0
        if local + 1 < lineUnits.count, lineUnits[local] == UTF16Unit.closeBracket, lineUnits[local + 1] == UTF16Unit.closeBracket {
            closing = 2
        }
        return WikilinkQuery(
            anchor: line.location + open,
            replaceRange: NSRange(location: line.location + open, length: local - open + closing),
            query: queryText
        )
    }

    static func acceptance(of linkTarget: String, for query: WikilinkQuery) -> MarkdownTextEdit {
        let replacement = "[[" + linkTarget + "]]"
        return MarkdownTextEdit(
            range: query.replaceRange,
            replacement: replacement,
            selection: NSRange(location: query.replaceRange.location + (replacement as NSString).length, length: 0)
        )
    }
}
