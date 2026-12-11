import CoreGraphics
import Foundation
import PlecCore

nonisolated struct TypeField: Hashable, Sendable, Identifiable {
    let name: String
    let label: String
    let kind: FieldKind
    let choices: [String]
    let choiceLabels: [String: String]
    let defaultChoice: String?
    let placement: FieldPlacement
    var isAttachment = false
    var isBuiltin = false

    var id: String {
        name
    }

    var traits: FieldKindTraits {
        FieldKindTraits.of(kind)
    }

    func label(forChoice value: String) -> String {
        choiceLabels[value] ?? value
    }
}

nonisolated enum CellEditorStyle: Sendable {
    case text
    case integer
    case choice
    case list
    case number
    case date
    case checkbox
    case readOnly
}

nonisolated enum FieldSorting: Sendable {
    case text
    case number
    case choiceOrder
}

nonisolated struct FieldKindTraits: Sendable {
    let editor: CellEditorStyle
    let sorting: FieldSorting
    let showsInTable: Bool
    let groupsKanban: Bool
    let columnWidth: CGFloat

    static let byKind: [FieldKind: FieldKindTraits] = [
        .text: FieldKindTraits(editor: .text, sorting: .text, showsInTable: true, groupsKanban: false, columnWidth: 160),
        .longText: FieldKindTraits(
            editor: .readOnly, sorting: .text, showsInTable: false, groupsKanban: false, columnWidth: 220
        ),
        .integer: FieldKindTraits(
            editor: .integer, sorting: .number, showsInTable: true, groupsKanban: false, columnWidth: 76
        ),
        .list: FieldKindTraits(editor: .list, sorting: .text, showsInTable: true, groupsKanban: false, columnWidth: 190),
        .choice: FieldKindTraits(
            editor: .choice, sorting: .choiceOrder, showsInTable: true, groupsKanban: true, columnWidth: 132
        ),
        .number: FieldKindTraits(
            editor: .number, sorting: .number, showsInTable: true, groupsKanban: false, columnWidth: 90
        ),
        .date: FieldKindTraits(editor: .date, sorting: .text, showsInTable: true, groupsKanban: false, columnWidth: 110),
        .checkbox: FieldKindTraits(
            editor: .checkbox, sorting: .text, showsInTable: true, groupsKanban: false, columnWidth: 76
        ),
        .url: FieldKindTraits(editor: .text, sorting: .text, showsInTable: true, groupsKanban: false, columnWidth: 180),
    ]

    static let unknown = FieldKindTraits(
        editor: .readOnly, sorting: .text, showsInTable: true, groupsKanban: false, columnWidth: 150
    )

    static func of(_ kind: FieldKind) -> FieldKindTraits {
        byKind[kind] ?? unknown
    }
}

nonisolated enum FieldDisplay {
    static func text(of value: FieldValue?, in field: TypeField) -> String {
        guard let value else {
            return ""
        }
        if case .text(let text) = value {
            return field.kind == .choice ? field.label(forChoice: text) : text
        }
        if case .integer(let number) = value {
            return String(number)
        }
        if case .list(let values) = value {
            return values.joined(separator: ", ")
        }
        if case .number(let number) = value {
            return FieldInput.formatted(number)
        }
        if case .date(let date) = value {
            return date
        }
        if case .bool(let isOn) = value {
            return isOn ? "\u{2713}" : ""
        }
        return reflected(value)
    }

    static func choice(of value: FieldValue?, in field: TypeField) -> String? {
        guard case .text(let text) = value, field.choices.contains(text) else {
            return nil
        }
        return text
    }

    static func list(of value: FieldValue?) -> [String] {
        if case .list(let values) = value {
            return values
        }
        if case .text(let text) = value, !text.isEmpty {
            return [text]
        }
        return []
    }

    private static func reflected(_ value: Any) -> String {
        let mirror = Mirror(reflecting: value)
        switch mirror.displayStyle {
        case .enum, .tuple, .collection, .set:
            return mirror.children.map { reflected($0.value) }.joined(separator: ", ")
        default:
            return String(describing: value)
        }
    }
}

nonisolated enum TypedValue: Equatable, Sendable {
    case set(FieldValue)
    case clear
    case invalid
}

nonisolated enum FieldInput {
    static func parse(_ typed: String, for field: TypeField) -> TypedValue {
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        switch field.traits.editor {
        case .text:
            return trimmed.isEmpty ? .clear : .set(.text(value: trimmed))
        case .integer:
            guard !trimmed.isEmpty else {
                return .clear
            }
            return Int64(trimmed).map { .set(.integer(value: $0)) } ?? .invalid
        case .choice:
            guard !trimmed.isEmpty else {
                return .clear
            }
            let match = field.choices.first {
                $0.caseInsensitiveCompare(trimmed) == .orderedSame
                    || field.label(forChoice: $0).caseInsensitiveCompare(trimmed) == .orderedSame
            }
            return match.map { .set(.text(value: $0)) } ?? .invalid
        case .list:
            return list(trimmed.split(separator: ",").map(String.init))
        case .number:
            guard !trimmed.isEmpty else {
                return .clear
            }
            return Double(trimmed.replacingOccurrences(of: ",", with: ".")).map { .set(.number(value: $0)) } ?? .invalid
        case .date:
            guard !trimmed.isEmpty else {
                return .clear
            }
            return isoDate(trimmed).map { .set(.date(value: $0)) } ?? .invalid
        case .checkbox, .readOnly:
            return .invalid
        }
    }

    static func formatted(_ number: Double) -> String {
        if number.rounded() == number, abs(number) < 1e15 {
            return String(Int64(number))
        }
        return String(number)
    }

    static func isoDate(_ typed: String) -> String? {
        let parts = typed.prefix(10).split(separator: "-")
        guard parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else {
            return nil
        }
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        guard let date = calendar.date(from: components),
            calendar.dateComponents([.year, .month, .day], from: date) == components
        else {
            return nil
        }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    static func list(_ values: [String]) -> TypedValue {
        var cleaned: [String] = []
        for value in values {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !cleaned.contains(trimmed) {
                cleaned.append(trimmed)
            }
        }
        return cleaned.isEmpty ? .clear : .set(.list(values: cleaned))
    }
}
