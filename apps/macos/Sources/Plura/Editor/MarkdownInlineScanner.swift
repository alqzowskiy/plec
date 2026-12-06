import Foundation

nonisolated enum MarkdownInlineScanner {
    static func scan(_ line: String) -> [MarkdownInlineSpan] {
        let units = Array(line.utf16)
        return scan(units: units, start: 0, end: units.count)
    }

    static func scan(units: [UInt16], start: Int, end: Int) -> [MarkdownInlineSpan] {
        guard start < end else { return [] }
        var state = ScanState(units: units, start: start, end: end)
        state.scanCodeSpans()
        state.scanLinksAndMath()
        state.scanEmphasis()
        state.scanEscapes()
        return state.spans.sorted {
            $0.range.location == $1.range.location ? $0.range.length > $1.range.length : $0.range.location < $1.range.location
        }
    }

    static func text(_ units: [UInt16], _ range: Range<Int>) -> String {
        String(decoding: units[range], as: UTF16.self)
    }

    static func wikilinkTarget(fromInner inner: String) -> String {
        var beforeAlias = inner.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? inner
        if beforeAlias.hasSuffix("\\"), beforeAlias.count < inner.count { beforeAlias.removeLast() }
        let beforeHeading = beforeAlias.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? beforeAlias
        return beforeHeading.trimmingCharacters(in: .whitespaces)
    }
}

nonisolated private struct Delimiter {
    let unit: UInt16
    var start: Int
    var length: Int
    let originalLength: Int
    let canOpen: Bool
    let canClose: Bool
}

nonisolated private struct ScanState {
    let units: [UInt16]
    let start: Int
    let end: Int
    var protected: [Bool]
    var spans: [MarkdownInlineSpan] = []

    init(units: [UInt16], start: Int, end: Int) {
        self.units = units
        self.start = start
        self.end = end
        self.protected = [Bool](repeating: false, count: end - start)
    }

    func isProtected(_ index: Int) -> Bool {
        protected[index - start]
    }

    mutating func protect(_ range: Range<Int>) {
        for index in range {
            protected[index - start] = true
        }
    }

    func isEscaped(_ index: Int) -> Bool {
        var backslashes = 0
        var cursor = index - 1
        while cursor >= start, units[cursor] == UTF16Unit.backslash {
            backslashes += 1
            cursor -= 1
        }
        return backslashes % 2 == 1
    }

    mutating func addSpan(_ kind: MarkdownInlineKind, _ range: Range<Int>, content: Range<Int>) {
        spans.append(
            MarkdownInlineSpan(
                kind: kind,
                range: NSRange(location: range.lowerBound, length: range.count),
                contentRange: NSRange(location: content.lowerBound, length: content.count)
            )
        )
    }

    mutating func scanCodeSpans() {
        var index = start
        while index < end {
            guard units[index] == UTF16Unit.backtick, !isEscaped(index) else {
                index += 1
                continue
            }
            let runStart = index
            while index < end, units[index] == UTF16Unit.backtick { index += 1 }
            let runLength = index - runStart
            var probe = index
            while probe < end {
                guard units[probe] == UTF16Unit.backtick else {
                    probe += 1
                    continue
                }
                let closeStart = probe
                while probe < end, units[probe] == UTF16Unit.backtick { probe += 1 }
                if probe - closeStart == runLength {
                    addSpan(.code, runStart..<probe, content: (runStart + runLength)..<closeStart)
                    protect(runStart..<probe)
                    index = probe
                    break
                }
            }
        }
    }

    mutating func scanLinksAndMath() {
        var index = start
        while index < end {
            if isProtected(index) {
                index += 1
                continue
            }
            let unit = units[index]
            if unit == UTF16Unit.backslash, index + 1 < end, UTF16Unit.isASCIIPunctuation(units[index + 1]) {
                index += 2
                continue
            }
            if unit == UTF16Unit.exclamation, opensWikilink(at: index + 1), let next = scanWikilink(at: index + 1, isEmbed: true) {
                index = next
                continue
            }
            if unit == UTF16Unit.exclamation, index + 1 < end, units[index + 1] == UTF16Unit.openBracket, !isProtected(index + 1),
                !opensWikilink(at: index + 1), let next = scanImage(at: index)
            {
                index = next
                continue
            }
            if unit == UTF16Unit.openBracket {
                if opensWikilink(at: index), let next = scanWikilink(at: index, isEmbed: false) {
                    index = next
                    continue
                }
                if scanLink(at: index) {
                    index += 1
                    continue
                }
            }
            if unit == UTF16Unit.dollar {
                index = scanMath(at: index)
                continue
            }
            index += 1
        }
    }

    func opensWikilink(at index: Int) -> Bool {
        index + 1 < end && units[index] == UTF16Unit.openBracket && units[index + 1] == UTF16Unit.openBracket
            && !isProtected(index) && !isProtected(index + 1)
    }

    mutating func scanWikilink(at index: Int, isEmbed: Bool) -> Int? {
        var probe = index + 2
        while probe + 1 < end {
            if isProtected(probe) { return nil }
            if units[probe] == UTF16Unit.openBracket, units[probe + 1] == UTF16Unit.openBracket { return nil }
            if units[probe] == UTF16Unit.closeBracket, units[probe + 1] == UTF16Unit.closeBracket { break }
            probe += 1
        }
        guard probe + 1 < end, units[probe] == UTF16Unit.closeBracket, units[probe + 1] == UTF16Unit.closeBracket else {
            return nil
        }
        let innerStart = index + 2
        let innerEnd = probe
        let inner = MarkdownInlineScanner.text(units, innerStart..<innerEnd)
        guard !inner.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        var contentStart = innerStart
        if let pipe = (innerStart..<innerEnd).first(where: { units[$0] == UTF16Unit.pipe }), pipe + 1 < innerEnd {
            contentStart = pipe + 1
        }
        let rangeStart = isEmbed ? index - 1 : index
        if isEmbed, let image = MarkdownImageReference.embed(inner: inner) {
            addSpan(.image(image), rangeStart..<(probe + 2), content: innerStart..<innerEnd)
            protect(rangeStart..<(probe + 2))
            return probe + 2
        }
        addSpan(
            .wikilink(target: MarkdownInlineScanner.wikilinkTarget(fromInner: inner), isEmbed: isEmbed),
            rangeStart..<(probe + 2),
            content: contentStart..<innerEnd
        )
        protect(rangeStart..<(probe + 2))
        return probe + 2
    }

    func linkParts(at index: Int, allowsEmptyText: Bool) -> (textEnd: Int, destinationEnd: Int, destination: String)? {
        var probe = index + 1
        var depth = 1
        while probe < end {
            if isProtected(probe) {
                probe += 1
                continue
            }
            let unit = units[probe]
            if unit == UTF16Unit.backslash {
                probe += 2
                continue
            }
            if unit == UTF16Unit.openBracket { depth += 1 }
            if unit == UTF16Unit.closeBracket {
                depth -= 1
                if depth == 0 { break }
            }
            probe += 1
        }
        guard probe + 1 < end, units[probe] == UTF16Unit.closeBracket, units[probe + 1] == UTF16Unit.openParenthesis,
            allowsEmptyText || probe > index + 1
        else { return nil }
        let textEnd = probe
        var destinationEnd = probe + 2
        var parentheses = 1
        var inAngle = false
        while destinationEnd < end {
            let unit = units[destinationEnd]
            if unit == UTF16Unit.backslash {
                destinationEnd += 2
                continue
            }
            if unit == 0x3C, destinationEnd == textEnd + 2 { inAngle = true }
            if unit == UTF16Unit.greaterThan { inAngle = false }
            if !inAngle {
                if unit == UTF16Unit.openParenthesis { parentheses += 1 }
                if unit == UTF16Unit.closeParenthesis {
                    parentheses -= 1
                    if parentheses == 0 { break }
                }
            }
            destinationEnd += 1
        }
        guard destinationEnd < end, units[destinationEnd] == UTF16Unit.closeParenthesis else { return nil }
        let raw = MarkdownInlineScanner.text(units, (textEnd + 2)..<destinationEnd).trimmingCharacters(in: .whitespaces)
        var destination: String
        if raw.hasPrefix("<"), let close = raw.firstIndex(of: ">") {
            destination = String(raw[raw.index(after: raw.startIndex)..<close])
        } else {
            destination = raw.split(whereSeparator: { $0 == " " || $0 == "\t" }).first.map(String.init) ?? ""
        }
        destination = destination.trimmingCharacters(in: .whitespaces)
        guard !destination.isEmpty else { return nil }
        return (textEnd, destinationEnd, destination)
    }

    mutating func scanLink(at index: Int) -> Bool {
        guard let parts = linkParts(at: index, allowsEmptyText: false) else { return false }
        addSpan(.link(destination: parts.destination), index..<(parts.destinationEnd + 1), content: (index + 1)..<parts.textEnd)
        protect(index..<(index + 1))
        protect(parts.textEnd..<(parts.destinationEnd + 1))
        return true
    }

    mutating func scanImage(at index: Int) -> Int? {
        guard let parts = linkParts(at: index + 1, allowsEmptyText: true) else { return nil }
        let alt = MarkdownInlineScanner.text(units, (index + 2)..<parts.textEnd)
        let reference = MarkdownImageReference.markdown(alt: alt, destination: parts.destination)
        addSpan(.image(reference), index..<(parts.destinationEnd + 1), content: (index + 2)..<parts.textEnd)
        protect(index..<(parts.destinationEnd + 1))
        return parts.destinationEnd + 1
    }

    mutating func scanMath(at index: Int) -> Int {
        if index + 1 < end, units[index + 1] == UTF16Unit.dollar {
            var next = index
            while next < end, units[next] == UTF16Unit.dollar { next += 1 }
            return next
        }
        guard index + 1 < end, !UTF16Unit.isWhitespace(units[index + 1]) else { return index + 1 }
        if index > start, UTF16Unit.isAlphanumeric(units[index - 1]) { return index + 1 }
        var probe = index + 1
        while probe < end {
            if isProtected(probe) { return index + 1 }
            let unit = units[probe]
            if unit == UTF16Unit.backslash {
                probe += 2
                continue
            }
            if unit == UTF16Unit.dollar {
                let closesCleanly = !UTF16Unit.isWhitespace(units[probe - 1])
                    && !(probe + 1 < end && UTF16Unit.isDigit(units[probe + 1]))
                    && !(probe + 1 < end && units[probe + 1] == UTF16Unit.dollar)
                guard closesCleanly else { return index + 1 }
                let source = MarkdownInlineScanner.text(units, (index + 1)..<probe)
                addSpan(.math(source: source), index..<(probe + 1), content: (index + 1)..<probe)
                protect(index..<(probe + 1))
                return probe + 1
            }
            probe += 1
        }
        return index + 1
    }

    mutating func scanEmphasis() {
        var delimiters = collectDelimiters()
        var closerIndex = 0
        while closerIndex < delimiters.count {
            let closer = delimiters[closerIndex]
            guard closer.canClose, closer.length > 0 else {
                closerIndex += 1
                continue
            }
            guard let openerIndex = findOpener(in: delimiters, before: closerIndex) else {
                closerIndex += 1
                continue
            }
            let opener = delimiters[openerIndex]
            let used: Int
            if closer.unit == UTF16Unit.tilde {
                used = closer.length
            } else {
                used = opener.length >= 2 && closer.length >= 2 ? 2 : 1
            }
            let kind: MarkdownInlineKind =
                closer.unit == UTF16Unit.tilde ? .strikethrough : (used == 2 ? .strong : .emphasis)
            let markerStart = opener.start + opener.length - used
            addSpan(kind, markerStart..<(closer.start + used), content: (markerStart + used)..<closer.start)
            delimiters[openerIndex].length -= used
            delimiters[closerIndex].length -= used
            delimiters[closerIndex].start += used
            if closerIndex - openerIndex > 1 {
                delimiters.removeSubrange((openerIndex + 1)..<closerIndex)
                closerIndex = openerIndex + 1
            }
            if delimiters[openerIndex].length == 0 {
                delimiters.remove(at: openerIndex)
                closerIndex -= 1
            }
            if delimiters[closerIndex].length == 0 {
                delimiters.remove(at: closerIndex)
            }
        }
    }

    func findOpener(in delimiters: [Delimiter], before closerIndex: Int) -> Int? {
        let closer = delimiters[closerIndex]
        var candidate = closerIndex - 1
        while candidate >= 0 {
            let opener = delimiters[candidate]
            if opener.unit == closer.unit, opener.canOpen, opener.length > 0 {
                if closer.unit == UTF16Unit.tilde {
                    if opener.length == closer.length { return candidate }
                } else {
                    let sum = opener.originalLength + closer.originalLength
                    let bothMultiplesOfThree = opener.originalLength % 3 == 0 && closer.originalLength % 3 == 0
                    let ruleOfThree = (opener.canClose || closer.canOpen) && sum % 3 == 0 && !bothMultiplesOfThree
                    if !ruleOfThree { return candidate }
                }
            }
            candidate -= 1
        }
        return nil
    }

    func collectDelimiters() -> [Delimiter] {
        var result: [Delimiter] = []
        var index = start
        while index < end {
            if isProtected(index) {
                index += 1
                continue
            }
            let unit = units[index]
            if unit == UTF16Unit.backslash, index + 1 < end, UTF16Unit.isASCIIPunctuation(units[index + 1]) {
                index += 2
                continue
            }
            guard unit == UTF16Unit.asterisk || unit == UTF16Unit.underscore || unit == UTF16Unit.tilde else {
                index += 1
                continue
            }
            let runStart = index
            while index < end, units[index] == unit, !isProtected(index) { index += 1 }
            let length = index - runStart
            if unit == UTF16Unit.tilde, length != 2 { continue }
            let previous: UInt16? = runStart > start ? units[runStart - 1] : nil
            let next: UInt16? = index < end ? units[index] : nil
            let nextIsWhitespace = next.map(UTF16Unit.isWhitespace) ?? true
            let previousIsWhitespace = previous.map(UTF16Unit.isWhitespace) ?? true
            let nextIsPunctuation = next.map(UTF16Unit.isPunctuation) ?? false
            let previousIsPunctuation = previous.map(UTF16Unit.isPunctuation) ?? false
            let leftFlanking = !nextIsWhitespace && (!nextIsPunctuation || previousIsWhitespace || previousIsPunctuation)
            let rightFlanking = !previousIsWhitespace && (!previousIsPunctuation || nextIsWhitespace || nextIsPunctuation)
            let canOpen: Bool
            let canClose: Bool
            if unit == UTF16Unit.underscore {
                canOpen = leftFlanking && (!rightFlanking || previousIsPunctuation)
                canClose = rightFlanking && (!leftFlanking || nextIsPunctuation)
            } else {
                canOpen = leftFlanking
                canClose = rightFlanking
            }
            result.append(
                Delimiter(unit: unit, start: runStart, length: length, originalLength: length, canOpen: canOpen, canClose: canClose)
            )
        }
        return result
    }

    mutating func scanEscapes() {
        var index = start
        while index + 1 < end {
            if !isProtected(index), !isProtected(index + 1), units[index] == UTF16Unit.backslash,
                UTF16Unit.isASCIIPunctuation(units[index + 1])
            {
                addSpan(.escape, index..<(index + 2), content: (index + 1)..<(index + 2))
                index += 2
                continue
            }
            index += 1
        }
    }
}
