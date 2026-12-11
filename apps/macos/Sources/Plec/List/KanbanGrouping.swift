import Foundation
import PlecCore

nonisolated struct KanbanLane: Identifiable, Equatable, Sendable {
    let id: String
    let value: String?
    let title: String
    var items: [ObjectSummary]
}

nonisolated struct CardDetail: Identifiable, Equatable, Sendable {
    let id: String
    let label: String
    let value: String
}

nonisolated enum KanbanGrouping {
    static let noValueID = "kanban.no-value"
    static let cardDetailLimit = 2

    static func canGroup(by field: TypeField) -> Bool {
        laneValues(of: field) != nil
    }

    static func laneValues(of field: TypeField) -> [String]? {
        guard field.traits.groupsKanban, !field.choices.isEmpty else {
            return nil
        }
        return field.choices
    }

    static func laneValue(of value: FieldValue?, in field: TypeField) -> String? {
        guard case .text(let text) = value, laneValues(of: field)?.contains(text) == true else {
            return nil
        }
        return text
    }

    static func fieldValue(forLane value: String?, in field: TypeField) -> FieldValue? {
        value.map { .text(value: $0) }
    }

    static func lanes(
        for items: [ObjectSummary],
        by field: TypeField,
        value: (ObjectSummary) -> FieldValue?
    ) -> [KanbanLane] {
        let values = laneValues(of: field) ?? []
        var grouped: [String: [ObjectSummary]] = [:]
        var withoutValue: [ObjectSummary] = []
        for item in items {
            if let lane = laneValue(of: value(item), in: field) {
                grouped[lane, default: []].append(item)
            } else {
                withoutValue.append(item)
            }
        }
        var lanes = values.map { choice in
            KanbanLane(id: choice, value: choice, title: field.label(forChoice: choice), items: grouped[choice] ?? [])
        }
        if !withoutValue.isEmpty {
            lanes.insert(
                KanbanLane(id: noValueID, value: nil, title: String(localized: "No value"), items: withoutValue),
                at: 0
            )
        }
        return lanes
    }

    static func cardDetails(
        of summary: ObjectSummary,
        fields: [TypeField],
        groupedBy grouping: TypeField,
        value: (String) -> FieldValue?
    ) -> [CardDetail] {
        var details: [CardDetail] = []
        for field in fields where field.name != grouping.name && TableColumns.showsInTable(field) {
            let shown = FieldDisplay.text(of: value(field.name), in: field)
            guard !shown.isEmpty else {
                continue
            }
            details.append(CardDetail(id: field.name, label: field.label, value: shown))
            if details.count == cardDetailLimit {
                break
            }
        }
        return details
    }
}
