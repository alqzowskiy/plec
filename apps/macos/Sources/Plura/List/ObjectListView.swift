import PluraCore
import SwiftUI

struct ObjectListView: View {
    let items: [ObjectSummary]
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List(selection: $model.selectedObjectID) {
            ForEach(items, id: \.id) { summary in
                ObjectRow(summary: summary)
                    .tag(summary.id)
                    .draggable(summary.dragPayload)
                    .contextMenu {
                        Button("Move to Trash", role: .destructive) {
                            Task {
                                await model.trashObject(id: summary.id)
                            }
                        }
                    }
            }
        }
        .listStyle(.inset)
    }
}

struct ObjectRow: View {
    let summary: ObjectSummary

    private var status: String? {
        summary.objectType == .idea ? summary.fields.text("status") : nil
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            TypeGlyph(type: summary.objectType)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(summary.title)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if let status {
                        ChoiceLabel(fieldName: "status", value: status)
                            .font(.caption)
                    }
                }
                if !summary.preview.isEmpty {
                    Text(summary.preview)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .padding(.vertical, 4)
    }
}
