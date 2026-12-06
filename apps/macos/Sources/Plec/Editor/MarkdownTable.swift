import Foundation

nonisolated enum MarkdownTableAlignment: Equatable, Sendable {
    case none
    case left
    case center
    case right
}

nonisolated struct MarkdownTableRowSyntax: Equatable, Sendable {
    let cellBounds: [NSRange]
    let cells: [NSRange]
    let pipes: [Int]
}

nonisolated enum MarkdownTableSyntax {
    static func containsPipe(units: [UInt16], start: Int, end: Int) -> Bool {
        var index = start
        while index < end {
            if units[index] == UTF16Unit.pipe { return true }
            index += 1
        }
        return false
    }

    static func separators(units: [UInt16], start: Int, end: Int) -> [Int] {
        var result: [Int] = []
        var index = start
        while index < end {
            let unit = units[index]
            if unit == UTF16Unit.backslash {
                index += 2
                continue
            }
            if unit == UTF16Unit.backtick {
                var runEnd = index
                while runEnd < end, units[runEnd] == UTF16Unit.backtick { runEnd += 1 }
                let length = runEnd - index
                var probe = runEnd
                var closed: Int?
                while probe < end {
                    guard units[probe] == UTF16Unit.backtick else {
                        probe += 1
                        continue
                    }
                    var closeEnd = probe
                    while closeEnd < end, units[closeEnd] == UTF16Unit.backtick { closeEnd += 1 }
                    if closeEnd - probe == length {
                        closed = closeEnd
                        break
                    }
                    probe = closeEnd
                }
                index = closed ?? runEnd
                continue
            }
            if unit == UTF16Unit.openBracket, index + 1 < end, units[index + 1] == UTF16Unit.openBracket {
                var probe = index + 2
                var closed: Int?
                while probe + 1 < end {
                    if units[probe] == UTF16Unit.openBracket, units[probe + 1] == UTF16Unit.openBracket { break }
                    if units[probe] == UTF16Unit.closeBracket, units[probe + 1] == UTF16Unit.closeBracket {
                        closed = probe + 2
                        break
                    }
                    probe += 1
                }
                if let closed {
                    index = closed
                    continue
                }
            }
            if unit == UTF16Unit.pipe { result.append(index) }
            index += 1
        }
        return result
    }

    static func row(units: [UInt16], start: Int, end: Int) -> MarkdownTableRowSyntax {
        let trimmed = MarkdownStructure.trimmedBounds(units: units, start: start, end: end)
        let all = separators(units: units, start: trimmed.lowerBound, end: trimmed.upperBound)
        var inner = all
        var cellStart = trimmed.lowerBound
        if let first = inner.first, first == trimmed.lowerBound {
            cellStart = first + 1
            inner.removeFirst()
        }
        var lastEnd = trimmed.upperBound
        if let last = inner.last, last == trimmed.upperBound - 1 {
            lastEnd = last
            inner.removeLast()
        }
        var bounds: [NSRange] = []
        for pipe in inner {
            bounds.append(NSRange(location: cellStart, length: pipe - cellStart))
            cellStart = pipe + 1
        }
        bounds.append(NSRange(location: cellStart, length: max(0, lastEnd - cellStart)))
        let cells = bounds.map { bound -> NSRange in
            let content = MarkdownStructure.trimmedBounds(units: units, start: bound.location, end: NSMaxRange(bound))
            return NSRange(location: content.lowerBound, length: content.count)
        }
        return MarkdownTableRowSyntax(cellBounds: bounds, cells: cells, pipes: all)
    }

    static func alignments(units: [UInt16], start: Int, end: Int) -> [MarkdownTableAlignment]? {
        guard containsPipe(units: units, start: start, end: end) else { return nil }
        let syntax = row(units: units, start: start, end: end)
        guard !syntax.pipes.isEmpty else { return nil }
        var result: [MarkdownTableAlignment] = []
        for cell in syntax.cells {
            guard cell.length > 0 else { return nil }
            var low = cell.location
            var high = NSMaxRange(cell)
            let leading = units[low] == 0x3A
            let trailing = high - low > 1 && units[high - 1] == 0x3A
            if leading { low += 1 }
            if trailing { high -= 1 }
            guard low < high, (low..<high).allSatisfy({ units[$0] == UTF16Unit.minus }) else { return nil }
            switch (leading, trailing) {
            case (true, true): result.append(.center)
            case (true, false): result.append(.left)
            case (false, true): result.append(.right)
            case (false, false): result.append(.none)
            }
        }
        return result
    }

    static func isTableStart(units: [UInt16], header: Range<Int>, delimiter: Range<Int>) -> Bool {
        guard containsPipe(units: units, start: header.lowerBound, end: header.upperBound),
            MarkdownLineScanner.scanBlock(units: units, start: header.lowerBound, end: header.upperBound) == .paragraph,
            let alignments = alignments(units: units, start: delimiter.lowerBound, end: delimiter.upperBound)
        else { return false }
        let headerRow = row(units: units, start: header.lowerBound, end: header.upperBound)
        guard !headerRow.pipes.isEmpty else { return false }
        return headerRow.cells.count == alignments.count
    }

    static func continuesTable(units: [UInt16], start: Int, end: Int) -> Bool {
        let trimmed = MarkdownStructure.trimmedBounds(units: units, start: start, end: end)
        guard !trimmed.isEmpty else { return false }
        if MarkdownStructure.fenceOpener(units: units, start: start, end: end) != nil { return false }
        if trimmed.count >= 2, units[trimmed.lowerBound] == UTF16Unit.dollar, units[trimmed.lowerBound + 1] == UTF16Unit.dollar {
            return false
        }
        return MarkdownLineScanner.scanBlock(units: units, start: start, end: end) == .paragraph
    }

    static func displayWidth(_ text: String) -> Int {
        var width = 0
        for character in text {
            width += characterWidth(character)
        }
        return width
    }

    static func characterWidth(_ character: Character) -> Int {
        guard let first = character.unicodeScalars.first else { return 0 }
        let value = first.value
        if value < 0x20 || (0x7F..<0xA0).contains(value) { return 0 }
        if value == 0x200B || value == 0x200C || value == 0x200D || value == 0xFEFF { return 0 }
        if character.unicodeScalars.contains(where: { $0.value == 0xFE0F }) { return 2 }
        if first.properties.isEmojiPresentation { return 2 }
        let wideRanges: [ClosedRange<UInt32>] = [
            0x1100...0x115F, 0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF, 0x4E00...0x9FFF,
            0xA000...0xA4CF, 0xA960...0xA97F, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE10...0xFE19,
            0xFE30...0xFE6F, 0xFF00...0xFF60, 0xFFE0...0xFFE6, 0x1F300...0x1F64F, 0x1F900...0x1F9FF,
            0x20000...0x3FFFD,
        ]
        return wideRanges.contains(where: { $0.contains(value) }) ? 2 : 1
    }
}

nonisolated struct MarkdownTablePosition: Equatable, Sendable {
    var row: Int
    var column: Int
}

nonisolated struct MarkdownTableModel: Equatable, Sendable {
    var indent: String
    var header: [String]
    var alignments: [MarkdownTableAlignment]
    var rows: [[String]]

    var columnCount: Int { header.count }
    var rowCount: Int { rows.count + 1 }

    init(indent: String = "", header: [String], alignments: [MarkdownTableAlignment], rows: [[String]]) {
        self.indent = indent
        self.header = header
        self.alignments = alignments
        self.rows = rows
    }

    init?(_ text: String) {
        let lines = text.components(separatedBy: "\n").map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
        guard lines.count >= 2 else { return nil }
        let headerUnits = Array(lines[0].utf16)
        let delimiterUnits = Array(lines[1].utf16)
        guard let alignments = MarkdownTableSyntax.alignments(units: delimiterUnits, start: 0, end: delimiterUnits.count) else {
            return nil
        }
        let header = Self.cells(of: lines[0])
        guard header.count == alignments.count else { return nil }
        var indentEnd = 0
        while indentEnd < headerUnits.count, UTF16Unit.isSpaceOrTab(headerUnits[indentEnd]) { indentEnd += 1 }
        self.indent = String(decoding: headerUnits[0..<indentEnd], as: UTF16.self)
        self.header = header
        self.alignments = alignments
        self.rows = lines.dropFirst(2).map(Self.cells(of:))
    }

    static func cells(of line: String) -> [String] {
        let units = Array(line.utf16)
        let syntax = MarkdownTableSyntax.row(units: units, start: 0, end: units.count)
        return syntax.cells.map { String(decoding: units[$0.location..<NSMaxRange($0)], as: UTF16.self) }
    }

    func cell(at position: MarkdownTablePosition) -> String {
        let row = position.row == 0 ? header : rows[position.row - 1]
        return position.column < row.count ? row[position.column] : ""
    }

    func formatted() -> (text: String, cells: [[NSRange]]) {
        let totalColumns = max(columnCount, rows.map(\.count).max() ?? 0)
        var widths = [Int](repeating: 1, count: totalColumns)
        for column in 0..<columnCount {
            widths[column] = 3
        }
        let allRows = [header] + rows.map { row in
            row.count >= columnCount ? row : row + [String](repeating: "", count: columnCount - row.count)
        }
        for row in allRows {
            for (column, cell) in row.enumerated() {
                widths[column] = max(widths[column], MarkdownTableSyntax.displayWidth(cell))
            }
        }
        var lines: [String] = []
        var ranges: [[NSRange]] = []
        var offset = 0
        for (index, row) in allRows.enumerated() {
            var line = indent + "|"
            var rowRanges: [NSRange] = []
            for (column, cell) in row.enumerated() {
                let alignment = column < alignments.count ? alignments[column] : .none
                let gap = widths[column] - MarkdownTableSyntax.displayWidth(cell)
                let before: Int
                switch alignment {
                case .right: before = gap
                case .center: before = gap / 2
                case .left, .none: before = 0
                }
                line += " " + String(repeating: " ", count: before)
                rowRanges.append(NSRange(location: offset + (line as NSString).length, length: (cell as NSString).length))
                line += cell + String(repeating: " ", count: gap - before) + " |"
            }
            lines.append(line)
            ranges.append(rowRanges)
            offset += (line as NSString).length + 1
            if index == 0 {
                var delimiter = indent + "|"
                for column in 0..<columnCount {
                    let width = widths[column]
                    let dashes: String
                    switch alignments[column] {
                    case .none: dashes = String(repeating: "-", count: width)
                    case .left: dashes = ":" + String(repeating: "-", count: width - 1)
                    case .right: dashes = String(repeating: "-", count: width - 1) + ":"
                    case .center: dashes = ":" + String(repeating: "-", count: width - 2) + ":"
                    }
                    delimiter += " " + dashes + " |"
                }
                lines.append(delimiter)
                offset += (delimiter as NSString).length + 1
            }
        }
        return (lines.joined(separator: "\n"), ranges)
    }

    static func empty(columns: Int, rows: Int) -> MarkdownTableModel {
        MarkdownTableModel(
            header: [String](repeating: "", count: columns),
            alignments: [MarkdownTableAlignment](repeating: .none, count: columns),
            rows: [[String]](repeating: [String](repeating: "", count: columns), count: rows)
        )
    }
}

nonisolated enum MarkdownTableCommand: Sendable {
    case nextCell
    case previousCell
    case newRow
    case addRow
    case deleteRow
    case addColumn
    case deleteColumn
    case format
}

nonisolated enum MarkdownTableEditing {
    static func blockRange(in structure: MarkdownStructure, line: Int) -> NSRange? {
        guard let lines = structure.tableBlockLines(around: line) else { return nil }
        let start = structure.contentRange(ofLine: lines.lowerBound).location
        let end = NSMaxRange(structure.contentRange(ofLine: lines.upperBound))
        return NSRange(location: start, length: end - start)
    }

    static func position(in blockText: NSString, caret: Int) -> MarkdownTablePosition {
        let clamped = min(max(caret, 0), blockText.length)
        var lineIndex = 0
        var lineStart = 0
        var index = 0
        while index < clamped {
            if blockText.character(at: index) == UTF16Unit.newline {
                lineIndex += 1
                lineStart = index + 1
            }
            index += 1
        }
        let lineRange = MarkdownEditing.lineContentRange(in: blockText, at: lineStart)
        let units = MarkdownEditing.units(of: blockText, in: lineRange)
        let syntax = MarkdownTableSyntax.row(units: units, start: 0, end: units.count)
        let local = clamped - lineRange.location
        var column = 0
        for (candidate, bound) in syntax.cellBounds.enumerated() where local >= bound.location {
            column = candidate
        }
        let row = lineIndex <= 1 ? 0 : lineIndex - 1
        return MarkdownTablePosition(row: row, column: column)
    }

    static func perform(_ command: MarkdownTableCommand, in text: NSString, block: NSRange, selection: NSRange) -> MarkdownTextEdit? {
        let blockText = text.substring(with: block) as NSString
        guard var model = MarkdownTableModel(blockText as String) else { return nil }
        let caret = selection.location - block.location
        var position = position(in: blockText, caret: caret)
        position.column = min(position.column, model.columnCount - 1)
        position.row = min(position.row, model.rowCount - 1)
        var selectsContent = false
        var offsetInCell: Int?
        switch command {
        case .nextCell:
            selectsContent = true
            if position.column + 1 < model.columnCount {
                position.column += 1
            } else if position.row + 1 < model.rowCount {
                position = MarkdownTablePosition(row: position.row + 1, column: 0)
            } else {
                model.rows.append([String](repeating: "", count: model.columnCount))
                position = MarkdownTablePosition(row: position.row + 1, column: 0)
            }
        case .previousCell:
            selectsContent = true
            if position.column > 0 {
                position.column -= 1
            } else if position.row > 0 {
                position = MarkdownTablePosition(row: position.row - 1, column: model.columnCount - 1)
            }
        case .newRow, .addRow:
            if command == .newRow, position.row == model.rowCount - 1, position.row > 0,
                model.rows[position.row - 1].allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty })
            {
                return exit(from: model, in: text, block: block)
            }
            model.rows.insert([String](repeating: "", count: model.columnCount), at: position.row)
            position = MarkdownTablePosition(row: position.row + 1, column: 0)
        case .deleteRow:
            guard position.row > 0 else { return nil }
            model.rows.remove(at: position.row - 1)
            position.row = min(position.row, model.rowCount - 1)
        case .addColumn:
            let column = position.column + 1
            model.header.insert("", at: column)
            model.alignments.insert(.none, at: column)
            for index in model.rows.indices where model.rows[index].count >= column {
                model.rows[index].insert("", at: column)
            }
            position.column = column
        case .deleteColumn:
            guard model.columnCount > 1 else { return nil }
            let column = position.column
            model.header.remove(at: column)
            model.alignments.remove(at: column)
            for index in model.rows.indices where model.rows[index].count > column {
                model.rows[index].remove(at: column)
            }
            position.column = min(column, model.columnCount - 1)
        case .format:
            offsetInCell = offset(in: blockText, caret: caret, position: position)
        }
        let output = model.formatted()
        let target = output.cells[position.row][position.column]
        let localSelection: NSRange
        if selectsContent {
            localSelection = target
        } else if let offsetInCell {
            localSelection = NSRange(location: target.location + min(offsetInCell, target.length), length: 0)
        } else {
            localSelection = NSRange(location: target.location, length: 0)
        }
        return minimized(
            MarkdownTextEdit(
                range: block,
                replacement: output.text,
                selection: NSRange(location: block.location + localSelection.location, length: localSelection.length)
            ),
            in: text
        )
    }

    private static func offset(in blockText: NSString, caret: Int, position: MarkdownTablePosition) -> Int {
        let lineIndex = position.row == 0 ? 0 : position.row + 1
        var lineStart = 0
        var line = 0
        var index = 0
        while line < lineIndex, index < blockText.length {
            if blockText.character(at: index) == UTF16Unit.newline {
                line += 1
                lineStart = index + 1
            }
            index += 1
        }
        let lineRange = MarkdownEditing.lineContentRange(in: blockText, at: lineStart)
        let units = MarkdownEditing.units(of: blockText, in: lineRange)
        let syntax = MarkdownTableSyntax.row(units: units, start: 0, end: units.count)
        guard position.column < syntax.cells.count else { return 0 }
        let cell = syntax.cells[position.column]
        return min(max(caret - lineRange.location - cell.location, 0), cell.length)
    }

    private static func exit(from model: MarkdownTableModel, in text: NSString, block: NSRange) -> MarkdownTextEdit {
        var trimmed = model
        trimmed.rows.removeLast()
        let tableText = trimmed.formatted().text
        var end = NSMaxRange(block)
        while end < text.length {
            let next = MarkdownEditing.lineContentRange(in: text, at: end + 1)
            guard text.substring(with: next).trimmingCharacters(in: .whitespaces).isEmpty else { break }
            end = NSMaxRange(next)
        }
        let replacement = tableText + (end < text.length ? "\n\n\n" : "\n\n")
        return minimized(
            MarkdownTextEdit(
                range: NSRange(location: block.location, length: end - block.location),
                replacement: replacement,
                selection: NSRange(location: block.location + (tableText as NSString).length + 2, length: 0)
            ),
            in: text
        )
    }

    static func insertTable(in text: NSString, selection: NSRange, columns: Int = 2, rows: Int = 1) -> MarkdownTextEdit {
        let output = MarkdownTableModel.empty(columns: columns, rows: rows).formatted()
        let anchor = min(NSMaxRange(selection), text.length)
        let line = MarkdownEditing.lineContentRange(in: text, at: anchor)
        let lineIsBlank = text.substring(with: line).trimmingCharacters(in: .whitespaces).isEmpty
        var prefix = ""
        var range: NSRange
        if lineIsBlank {
            range = line
            if line.location > 0 {
                let previous = MarkdownEditing.lineContentRange(in: text, at: line.location - 1)
                if !text.substring(with: previous).trimmingCharacters(in: .whitespaces).isEmpty { prefix = "\n" }
            }
        } else {
            range = NSRange(location: NSMaxRange(line), length: 0)
            prefix = "\n\n"
        }
        var suffix = ""
        let lineEnd = NSMaxRange(line)
        if lineEnd < text.length {
            let next = MarkdownEditing.lineContentRange(in: text, at: lineEnd + 1)
            if !text.substring(with: next).trimmingCharacters(in: .whitespaces).isEmpty { suffix = "\n" }
        }
        let replacement = prefix + output.text + suffix
        let firstCell = output.cells[0][0]
        return MarkdownTextEdit(
            range: range,
            replacement: replacement,
            selection: NSRange(location: range.location + (prefix as NSString).length + firstCell.location, length: 0)
        )
    }

    static func minimized(_ edit: MarkdownTextEdit, in text: NSString) -> MarkdownTextEdit {
        let old = text.substring(with: edit.range) as NSString
        let new = edit.replacement as NSString
        let limit = min(old.length, new.length)
        var prefix = 0
        while prefix < limit, old.character(at: prefix) == new.character(at: prefix) { prefix += 1 }
        var suffix = 0
        while suffix < limit - prefix, old.character(at: old.length - 1 - suffix) == new.character(at: new.length - 1 - suffix) {
            suffix += 1
        }
        return MarkdownTextEdit(
            range: NSRange(location: edit.range.location + prefix, length: old.length - prefix - suffix),
            replacement: new.substring(with: NSRange(location: prefix, length: new.length - prefix - suffix)),
            selection: edit.selection
        )
    }
}
