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
        case .readOnly:
            return .invalid
        }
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
