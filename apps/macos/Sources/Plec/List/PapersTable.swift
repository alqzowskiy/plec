import PlecCore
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

enum PaperSort: String, CaseIterable, Identifiable {
    case title
    case newest
    case status
    case stance

    static let storageKey = "papers.sort"

    var id: String {
        rawValue
    }

    var title: String {
        switch self {
        case .title: String(localized: "Title")
        case .newest: String(localized: "Newest First")
        case .status: String(localized: "Status")
        case .stance: String(localized: "Stance")
        }
    }

    func sorted(_ rows: [PaperRow]) -> [PaperRow] {
        let byTitle = KeyPathComparator(\PaperRow.title, comparator: .localizedStandard)
        switch self {
        case .title:
            return rows.sorted(using: [byTitle])
        case .newest:
            return rows.sorted(using: [KeyPathComparator(\PaperRow.year, order: .reverse), byTitle])
        case .status:
            return rows.sorted(using: [KeyPathComparator(\PaperRow.statusRank), byTitle])
        case .stance:
            return rows.sorted(using: [KeyPathComparator(\PaperRow.stanceRank), byTitle])
        }
    }
}

struct PaperSortMenu: View {
    @AppStorage(PaperSort.storageKey) private var sort = PaperSort.title.rawValue

    var body: some View {
        Menu {
            Picker("Sort", selection: $sort) {
                ForEach(PaperSort.allCases) { option in
                    Text(option.title).tag(option.rawValue)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .font(.system(size: 11, weight: .medium))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .foregroundStyle(Palette.textTertiary)
        .fixedSize()
        .help("Sort")
        .accessibilityLabel("Sort")
    }
}

struct PapersTable: View {
    let items: [ObjectSummary]
    @Environment(AppModel.self) private var model
    @AppStorage(PaperSort.storageKey) private var sort = PaperSort.title.rawValue

    private var rows: [PaperRow] {
        (PaperSort(rawValue: sort) ?? .title).sorted(items.map(PaperRow.init))
    }

    var body: some View {
        @Bindable var model = model
        List(selection: $model.selectedObjectID) {
            ForEach(rows) { row in
                PaperListRow(row: row, viewers: model.sync.viewers(of: row.id))
                    .tag(row.id)
                    .draggable(row.summary.dragPayload)
                    .listRowSeparatorTint(Palette.line)
                    .contextMenu {
                        Button("Move to Trash", role: .destructive) {
                            Task {
                                await model.trashObject(id: row.id)
                            }
                        }
                    }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }
}

struct PaperListRow: View {
    let row: PaperRow
    var viewers: [ObjectViewer] = []

    private var caption: String {
        [row.year == 0 ? "" : String(row.year), row.directions]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            ChoiceGlyph(fieldName: "status", value: row.status)
                .font(.system(size: 13))
                .padding(.top, 1)
                .help(DisplayText.choice(row.status))
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .top, spacing: 8) {
                    Text(row.title)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(2)
                    Spacer(minLength: 0)
                    ViewerAvatars(viewers: viewers)
                }
                HStack(spacing: 6) {
                    Text(caption)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if row.stance != "unknown" {
                        ChoiceLabel(fieldName: "stance", value: row.stance)
                    }
                }
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}
