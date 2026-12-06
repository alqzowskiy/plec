import PluraCore
import SwiftUI

nonisolated struct PaperRow: Identifiable, Sendable {
    let summary: ObjectSummary
    let id: String
    let title: String
    let year: Int
    let directions: String
    let stance: String
    let status: String
    let stanceRank: Int
    let statusRank: Int

    init(_ summary: ObjectSummary) {
        self.summary = summary
        id = summary.id
        title = summary.title
        year = Int(summary.fields.integer("year") ?? 0)
        directions = summary.fields.list("directions").joined(separator: ", ")
        stance = summary.fields.text("stance") ?? "unknown"
        status = summary.fields.text("status") ?? "to_read"
        stanceRank = ["supports", "contradicts", "neutral", "unknown"].firstIndex(of: stance) ?? 3
        statusRank = ["to_read", "reading", "read"].firstIndex(of: status) ?? 0
    }
}

struct PapersTable: View {
    let items: [ObjectSummary]
    @Environment(AppModel.self) private var model
    @State private var sortOrder = [KeyPathComparator(\PaperRow.title, comparator: .localizedStandard)]

    private var rows: [PaperRow] {
        items.map(PaperRow.init).sorted(using: sortOrder)
    }

    var body: some View {
        @Bindable var model = model
        Table(of: PaperRow.self, selection: $model.selectedObjectID, sortOrder: $sortOrder) {
            TableColumn("Title", value: \.title, comparator: .localizedStandard) { row in
                Text(row.title)
                    .lineLimit(1)
                    .help(row.title)
            }
            .width(min: 160, ideal: 280)
            TableColumn("Year", value: \.year) { row in
                Text(row.year == 0 ? "" : String(row.year))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .width(min: 44, ideal: 48, max: 60)
            TableColumn("Directions", value: \.directions) { row in
                Text(row.directions)
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
                    .help(row.directions)
            }
            .width(min: 80, ideal: 150)
            TableColumn("Stance", value: \.stanceRank) { row in
                ChoiceLabel(fieldName: "stance", value: row.stance)
            }
            .width(min: 90, ideal: 110, max: 140)
            TableColumn("Status", value: \.statusRank) { row in
                ChoiceLabel(fieldName: "status", value: row.status)
            }
            .width(min: 84, ideal: 100, max: 130)
        } rows: {
            ForEach(rows) { row in
                TableRow(row)
                    .draggable(row.summary.dragPayload)
            }
        }
        .alternatingRowBackgrounds(.disabled)
        .contextMenu(forSelectionType: String.self) { identifiers in
            if let identifier = identifiers.first {
                Button("Move to Trash", role: .destructive) {
                    Task {
                        await model.trashObject(id: identifier)
                    }
                }
            }
        }
    }
}
