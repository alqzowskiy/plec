import Foundation

nonisolated struct MarkdownStructure: Sendable {
    private(set) var lineStarts: [Int] = [0]
    private(set) var lineEnds: [Int] = [0]
    private(set) var contexts: [MarkdownLineContext] = [.text]
    private(set) var length = 0

    init() {}

    init(units: [UInt16]) {
        rebuild(units: units)
    }

    init(_ text: String) {
        self.init(units: Array(text.utf16))
    }

    var lineCount: Int { lineStarts.count }

    func lineIndex(containing offset: Int) -> Int {
        var low = 0
        var high = lineStarts.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if lineStarts[middle] <= offset {
                low = middle
            } else {
                high = middle - 1
            }
        }
        return low
    }

    func contentRange(ofLine index: Int) -> NSRange {
        NSRange(location: lineStarts[index], length: lineEnds[index] - lineStarts[index])
    }

    func fullRange(ofLine index: Int) -> NSRange {
        let end = index + 1 < lineStarts.count ? lineStarts[index + 1] : length
        return NSRange(location: lineStarts[index], length: end - lineStarts[index])
    }

    func lineIndices(intersecting range: NSRange) -> ClosedRange<Int> {
        let first = lineIndex(containing: range.location)
        let last = lineIndex(containing: NSMaxRange(range))
        return first...max(first, last)
    }

    func mathBlockLines(around index: Int) -> ClosedRange<Int>? {
        guard contexts.indices.contains(index) else { return nil }
        switch contexts[index] {
        case .mathSingleLine:
            return index...index
        case .mathOpen, .mathContent, .mathClose:
            var first = index
            while first > 0, contexts[first] != .mathOpen { first -= 1 }
            var last = index
            while last < contexts.count - 1, contexts[last] != .mathClose { last += 1 }
            return first...last
        default:
            return nil
        }
    }

    func tableBlockLines(around index: Int) -> ClosedRange<Int>? {
        guard contexts.indices.contains(index), contexts[index].isTable else { return nil }
        var first = index
        while first > 0, contexts[first] != .tableHeader { first -= 1 }
        var last = index
        while last + 1 < contexts.count, contexts[last + 1] == .tableDelimiter || contexts[last + 1] == .tableRow { last += 1 }
        return first...last
    }

    func blockLines(around index: Int) -> ClosedRange<Int>? {
        mathBlockLines(around: index) ?? tableBlockLines(around: index)
    }

    @discardableResult
    mutating func update(units: [UInt16], editedRange: NSRange, changeInLength: Int) -> [Int] {
        let oldContexts = contexts
        let oldCount = lineStarts.count
        rebuild(units: units)
        let edited = lineIndices(intersecting: editedRange)
        let shift = lineStarts.count - oldCount
        var changed: [Int] = []
        for index in 0..<min(edited.lowerBound, oldContexts.count) where contexts[index] != oldContexts[index] {
            changed.append(index)
        }
        if edited.upperBound + 1 < lineStarts.count {
            for index in (edited.upperBound + 1)..<lineStarts.count {
                let oldIndex = index - shift
                if oldIndex < 0 || oldIndex >= oldContexts.count || oldContexts[oldIndex] != contexts[index] {
                    changed.append(index)
                }
            }
        }
        return changed
    }

    mutating func rebuild(units: [UInt16]) {
        length = units.count
        var starts = [0]
        var ends: [Int] = []
        starts.reserveCapacity(units.count / 40 + 1)
        ends.reserveCapacity(units.count / 40 + 1)
        var index = 0
        while index < units.count {
            let unit = units[index]
            if unit == UTF16Unit.newline || unit == 0x2029 {
                ends.append(index)
                starts.append(index + 1)
            } else if unit == UTF16Unit.carriageReturn {
                ends.append(index)
                if index + 1 < units.count, units[index + 1] == UTF16Unit.newline {
                    index += 1
                }
                starts.append(index + 1)
            }
            index += 1
        }
        ends.append(units.count)
        lineStarts = starts
        lineEnds = ends
        contexts = Self.classify(units: units, starts: starts, ends: ends)
    }

    private static func classify(units: [UInt16], starts: [Int], ends: [Int]) -> [MarkdownLineContext] {
        var result = [MarkdownLineContext](repeating: .text, count: starts.count)
        var line = 0
        while line < starts.count {
            let start = starts[line]
            let end = ends[line]
            if let fence = fenceOpener(units: units, start: start, end: end) {
                result[line] = .codeFenceOpen
                var next = line + 1
                while next < starts.count {
                    if isFenceCloser(units: units, start: starts[next], end: ends[next], fence: fence) {
                        result[next] = .codeFenceClose
                        break
                    }
                    result[next] = .codeContent
                    next += 1
                }
                line = next + 1
                continue
            }
            let trimmed = trimmedBounds(units: units, start: start, end: end)
            if startsWithDoubleDollar(units: units, start: trimmed.lowerBound, end: trimmed.upperBound) {
                if trimmed.count >= 5, endsWithDoubleDollar(units: units, start: trimmed.lowerBound + 2, end: trimmed.upperBound) {
                    result[line] = .mathSingleLine
                    line += 1
                    continue
                }
                if !containsDoubleDollar(units: units, start: trimmed.lowerBound + 2, end: trimmed.upperBound),
                    let close = mathCloser(units: units, starts: starts, ends: ends, after: line)
                {
                    result[line] = .mathOpen
                    for inner in (line + 1)..<close {
                        result[inner] = .mathContent
                    }
                    result[close] = .mathClose
                    line = close + 1
                    continue
                }
            }
            if line + 1 < starts.count,
                MarkdownTableSyntax.isTableStart(units: units, header: start..<end, delimiter: starts[line + 1]..<ends[line + 1])
            {
                result[line] = .tableHeader
                result[line + 1] = .tableDelimiter
                var next = line + 2
                while next < starts.count, MarkdownTableSyntax.continuesTable(units: units, start: starts[next], end: ends[next]) {
                    result[next] = .tableRow
                    next += 1
                }
                line = next
                continue
            }
            line += 1
        }
        return result
    }

    private static func mathCloser(units: [UInt16], starts: [Int], ends: [Int], after line: Int) -> Int? {
        var next = line + 1
        while next < starts.count {
            let trimmed = trimmedBounds(units: units, start: starts[next], end: ends[next])
            if trimmed.isEmpty { return nil }
            if endsWithDoubleDollar(units: units, start: trimmed.lowerBound, end: trimmed.upperBound) {
                return next
            }
            next += 1
        }
        return nil
    }

    struct Fence: Equatable {
        let unit: UInt16
        let length: Int
    }

    static func fenceOpener(units: [UInt16], start: Int, end: Int) -> Fence? {
        var index = start
        while index < end, UTF16Unit.isSpaceOrTab(units[index]) { index += 1 }
        guard index < end else { return nil }
        let unit = units[index]
        guard unit == UTF16Unit.backtick || unit == UTF16Unit.tilde else { return nil }
        var runEnd = index
        while runEnd < end, units[runEnd] == unit { runEnd += 1 }
        let length = runEnd - index
        guard length >= 3 else { return nil }
        if unit == UTF16Unit.backtick {
            for position in runEnd..<end where units[position] == UTF16Unit.backtick {
                return nil
            }
        }
        return Fence(unit: unit, length: length)
    }

    static func isFenceCloser(units: [UInt16], start: Int, end: Int, fence: Fence) -> Bool {
        var index = start
        while index < end, UTF16Unit.isSpaceOrTab(units[index]) { index += 1 }
        var runEnd = index
        while runEnd < end, units[runEnd] == fence.unit { runEnd += 1 }
        guard runEnd - index >= fence.length else { return false }
        for position in runEnd..<end where !UTF16Unit.isSpaceOrTab(units[position]) {
            return false
        }
        return true
    }

    static func trimmedBounds(units: [UInt16], start: Int, end: Int) -> Range<Int> {
        var low = start
        var high = end
        while low < high, UTF16Unit.isSpaceOrTab(units[low]) { low += 1 }
        while high > low, UTF16Unit.isSpaceOrTab(units[high - 1]) { high -= 1 }
        return low..<high
    }

    private static func startsWithDoubleDollar(units: [UInt16], start: Int, end: Int) -> Bool {
        end - start >= 2 && units[start] == UTF16Unit.dollar && units[start + 1] == UTF16Unit.dollar
    }

    private static func endsWithDoubleDollar(units: [UInt16], start: Int, end: Int) -> Bool {
        end - start >= 2 && units[end - 1] == UTF16Unit.dollar && units[end - 2] == UTF16Unit.dollar
    }

    private static func containsDoubleDollar(units: [UInt16], start: Int, end: Int) -> Bool {
        guard end - start >= 2 else { return false }
        for index in start..<(end - 1) where units[index] == UTF16Unit.dollar && units[index + 1] == UTF16Unit.dollar {
            return true
        }
        return false
    }
}
