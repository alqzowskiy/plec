import CoreGraphics
import Foundation
import PlecCore

nonisolated struct TableColumnSpec: Identifiable, Hashable, Sendable {
    enum Content: Hashable, Sendable {
        case title
        case field(TypeField)
        case tags
        case updated
    }

    static let titleID = "title"
    static let tagsID = "tags"
    static let updatedID = "updated"

    let id: String
    let title: String
    let content: Content
    let width: CGFloat

    var isHideable: Bool {
        content != .title
    }

    var field: TypeField? {
        if case .field(let field) = content {
            return field
        }
        return nil
    }

    static func fieldID(_ name: String) -> String {
        "field.\(name)"
    }
}

nonisolated enum TableColumns {
    static let titleMinimumWidth: CGFloat = 240
    static let tagsWidth: CGFloat = 160
    static let updatedWidth: CGFloat = 118

    static func all(for fields: [TypeField]) -> [TableColumnSpec] {
        let title = TableColumnSpec(
            id: TableColumnSpec.titleID,
            title: String(localized: "Title"),
            content: .title,
            width: titleMinimumWidth
        )
        let fieldColumns = fields.filter(showsInTable).map { field in
            TableColumnSpec(
                id: TableColumnSpec.fieldID(field.name),
                title: field.label,
                content: .field(field),
                width: field.traits.columnWidth
            )
        }
        let tags = TableColumnSpec(
            id: TableColumnSpec.tagsID,
            title: String(localized: "Tags"),
            content: .tags,
            width: tagsWidth
        )
        let updated = TableColumnSpec(
            id: TableColumnSpec.updatedID,
            title: String(localized: "Updated"),
            content: .updated,
            width: updatedWidth
        )
        return [title] + fieldColumns + [tags, updated]
    }

    static func showsInTable(_ field: TypeField) -> Bool {
        field.placement != .body && !field.isAttachment && field.traits.showsInTable
    }

    static func visible(_ columns: [TableColumnSpec], hiding hidden: Set<String>) -> [TableColumnSpec] {
        columns.filter { !$0.isHideable || !hidden.contains($0.id) }
    }
}

nonisolated struct TableWidths: Equatable, Sendable {
    let byColumn: [String: CGFloat]
    let total: CGFloat

    subscript(_ id: String) -> CGFloat {
        byColumn[id] ?? 0
    }
}

nonisolated enum TableLayout {
    static let rowInset: CGFloat = 8
    static let rowHeight: CGFloat = 32
    static let headerHeight: CGFloat = 30
    static let cellPadding: CGFloat = 8

    static func widths(for columns: [TableColumnSpec], available: CGFloat) -> TableWidths {
        let fixed = columns.filter { $0.content != .title }.map(\.width).reduce(0, +)
        var byColumn: [String: CGFloat] = [:]
        for column in columns {
            byColumn[column.id] = column.width
        }
        if let title = columns.first(where: { $0.content == .title }) {
            byColumn[title.id] = max(title.width, available - fixed - rowInset * 2)
        }
        let total = byColumn.values.reduce(0, +) + rowInset * 2
        return TableWidths(byColumn: byColumn, total: max(total, available))
    }
}

nonisolated enum TableSorting {
    enum Key: Equatable {
        case empty
        case number(Double)
        case text(String)
    }

    static func sorted(_ items: [ObjectSummary], by sort: TableSort, in columns: [TableColumnSpec]) -> [ObjectSummary] {
        let column = columns.first { $0.id == sort.column } ?? columns.first { $0.content == .title }
        guard let column else {
            return items
        }
        let keyed = items.map { ($0, key(of: column, in: $0)) }
        return keyed.sorted { first, second in
            switch compare(first.1, second.1, ascending: sort.ascending) {
            case .orderedAscending: true
            case .orderedDescending: false
            case .orderedSame: precedes(first.0, second.0)
            }
        }.map(\.0)
    }

    static func key(of column: TableColumnSpec, in summary: ObjectSummary) -> Key {
        switch column.content {
        case .title:
            return summary.title.isEmpty ? .empty : .text(summary.title)
        case .tags:
            return summary.tags.isEmpty ? .empty : .text(summary.tags.joined(separator: ", "))
        case .updated:
            if let date = UpdatedStamp.date(summary.updated) {
                return .number(date.timeIntervalSinceReferenceDate)
            }
            return summary.updated.isEmpty ? .empty : .text(summary.updated)
        case .field(let field):
            return key(of: summary.fields.value(named: field.name), in: field)
        }
    }

    static func key(of value: FieldValue?, in field: TypeField) -> Key {
        let shown = FieldDisplay.text(of: value, in: field)
        switch field.traits.sorting {
        case .number:
            if case .integer(let number) = value {
                return .number(Double(number))
            }
            if case .number(let number) = value {
                return .number(number)
            }
            if let number = Double(shown) {
                return .number(number)
            }
        case .choiceOrder:
            if case .text(let choice) = value, let rank = field.choices.firstIndex(of: choice) {
                return .number(Double(rank))
            }
        case .text:
            break
        }
        return shown.isEmpty ? .empty : .text(shown)
    }

    static func compare(_ first: Key, _ second: Key, ascending: Bool) -> ComparisonResult {
        let result: ComparisonResult
        switch (first, second) {
        case (.empty, .empty):
            return .orderedSame
        case (.empty, _):
            return .orderedDescending
        case (_, .empty):
            return .orderedAscending
        case (.number(let left), .number(let right)):
            result = left < right ? .orderedAscending : (left > right ? .orderedDescending : .orderedSame)
        case (.text(let left), .text(let right)):
            result = left.localizedStandardCompare(right)
        case (.number, .text):
            result = .orderedAscending
        case (.text, .number):
            result = .orderedDescending
        }
        guard !ascending else {
            return result
        }
        switch result {
        case .orderedAscending: return .orderedDescending
        case .orderedDescending: return .orderedAscending
        case .orderedSame: return .orderedSame
        }
    }

    private static func precedes(_ first: ObjectSummary, _ second: ObjectSummary) -> Bool {
        switch first.title.localizedStandardCompare(second.title) {
        case .orderedAscending: true
        case .orderedDescending: false
        case .orderedSame: first.id < second.id
        }
    }
}

nonisolated enum TableNavigation {
    static func move(from current: String?, by offset: Int, in ids: [String]) -> String? {
        guard !ids.isEmpty else {
            return nil
        }
        guard let current, let index = ids.firstIndex(of: current) else {
            return offset >= 0 ? ids.first : ids.last
        }
        return ids[min(max(index + offset, 0), ids.count - 1)]
    }
}

nonisolated enum UpdatedStamp {
    static func date(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            return nil
        }
        let styles: [Date.ISO8601FormatStyle] = [
            .iso8601,
            Date.ISO8601FormatStyle(timeZoneSeparator: .colon),
            Date.ISO8601FormatStyle(includingFractionalSeconds: true),
            Date.ISO8601FormatStyle().year().month().day(),
        ]
        for style in styles {
            if let date = try? style.parse(trimmed) {
                return date
            }
        }
        return nil
    }

    static func display(_ raw: String, now: Date = .now) -> String {
        guard let date = date(raw) else {
            return raw
        }
        if Calendar.current.isDate(date, inSameDayAs: now) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        return date.formatted(date: .abbreviated, time: .omitted)
    }
}
