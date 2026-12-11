import PlecCore
import SwiftUI

struct ObjectListView: View {
    let items: [ObjectSummary]
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List(selection: $model.selectedObjectID) {
            ForEach(items, id: \.id) { summary in
                ObjectRow(
                    summary: summary,
                    viewers: model.sync.viewers(of: summary.id),
                    staleness: model.projectMemory.staleness(of: summary.id)
                )
                    .tag(summary.id)
                    .draggable(summary.dragPayload)
                    .listRowSeparatorTint(Palette.line)
                    .contextMenu {
                        Button("Move to Trash", role: .destructive) {
                            Task {
                                await model.trashObject(id: summary.id)
                            }
                        }
                    }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }
}

struct ObjectRow: View {
    let summary: ObjectSummary
    var viewers: [ObjectViewer] = []
    var staleness: NoteStaleness?

    private var status: String? {
        summary.objectType == .idea ? summary.fields.text("status") : nil
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            TypeGlyph(type: summary.objectType, size: 20)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(summary.title)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    ViewerAvatars(viewers: viewers)
                    if let staleness, ProjectMemoryDisplay.showsBadge(staleness) {
                        StaleBadge(staleness: staleness)
                    }
                    if let status {
                        ChoiceLabel(fieldName: "status", value: status)
                            .font(.caption)
                    }
                }
                if !summary.preview.isEmpty {
                    Text(summary.preview)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .padding(.vertical, 4)
    }
}
