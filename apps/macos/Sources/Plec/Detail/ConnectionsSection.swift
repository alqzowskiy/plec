import PlecCore
import SwiftUI

struct ConnectionsSection: View {
    let editor: ObjectEditorModel
    let detail: ObjectDetail
    let onCreateMissing: (String, ObjectType) -> Void
    @Environment(AppModel.self) private var model
    @State private var isAddingRelation = false

    private var outgoing: [ConnectionRow] {
        Connections.outgoing(links: detail.links, relations: detail.relations)
    }

    private var isEmpty: Bool {
        outgoing.isEmpty && detail.backlinks.isEmpty && detail.boards.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Connections")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.textSecondary)
                Spacer(minLength: 0)
                Button {
                    isAddingRelation = true
                } label: {
                    Label("Add Connection", systemImage: "plus")
                        .font(.callout)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Palette.textSecondary)
                .popover(isPresented: $isAddingRelation, arrowEdge: .bottom) {
                    RelationPicker(excludedID: detail.id) { targetID, type in
                        isAddingRelation = false
                        Task {
                            await editor.addRelation(to: targetID, type: type)
                        }
                    }
                }
            }
            if isEmpty {
                Text(
                    String(
                        localized: "Type [[ in the text to link another object. While the link list is open, Tab says how the two relate, for example Supports or Builds on. Objects that link here appear in this list too."
                    )
                )
                    .font(.callout)
                    .foregroundStyle(Palette.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !outgoing.isEmpty {
                group(String(localized: "From here")) {
                    ForEach(outgoing) { row in
                        OutgoingConnectionRow(row: row, editor: editor, open: open, create: onCreateMissing)
                    }
                }
            }
            if !detail.backlinks.isEmpty {
                group(String(localized: "To here")) {
                    ForEach(Array(detail.backlinks.enumerated()), id: \.offset) { _, backlink in
                        ReferenceRow(
                            type: backlink.objectType,
                            title: backlink.title,
                            caption: DisplayText.backlinkKind(backlink.kind)
                        ) {
                            open(backlink.id)
                        }
                    }
                }
            }
            if !detail.boards.isEmpty {
                group(String(localized: "On boards")) {
                    FlowLayout(spacing: 6) {
                        ForEach(detail.boards, id: \.path) { board in
                            Button {
                                model.selection = .board(board.path)
                            } label: {
                                Label(board.name, systemImage: "rectangle.3.group")
                                    .font(.callout)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(
                                        Color.primary.opacity(0.06),
                                        in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private func group(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Palette.textTertiary)
                .padding(.bottom, 2)
            content()
        }
    }

    private func open(_ objectID: String) {
        Task {
            await editor.flush()
            await model.open(objectID: objectID)
        }
    }
}

struct OutgoingConnectionRow: View {
    let row: ConnectionRow
    let editor: ObjectEditorModel
    let open: (String) -> Void
    let create: (String, ObjectType) -> Void
    @State private var isHovered = false
    @Environment(\.typeCatalog) private var catalog

    private var caption: String {
        if row.isMissing, row.isMentioned, row.relationTypes.isEmpty {
            return String(localized: "Not created yet")
        }
        if row.relationTypes.isEmpty {
            return String(localized: "Mentioned in the text")
        }
        return row.relationTypes.map(DisplayText.relation).joined(separator: ", ")
    }

    var body: some View {
        HStack(spacing: 9) {
            Button {
                if let target = row.target {
                    open(target.id)
                }
            } label: {
                HStack(spacing: 9) {
                    if let type = row.target?.objectType {
                        TypeGlyph(type: type, size: 20)
                    } else {
                        Image(systemName: "questionmark.square.dashed")
                            .foregroundStyle(.tertiary)
                            .frame(width: 20, height: 20)
                    }
                    Text(row.name.isEmpty ? String(localized: "Missing object") : row.name)
                        .lineLimit(1)
                        .foregroundStyle(row.isMissing ? Palette.textSecondary : Palette.textPrimary)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(row.target == nil)
            menu
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            Color.primary.opacity(isHovered ? 0.06 : 0),
            in: RoundedRectangle(cornerRadius: Metrics.cornerSmall, style: .continuous)
        )
        .padding(.horizontal, -8)
        .onHover { hovering in
            isHovered = hovering
        }
    }

    @ViewBuilder
    private var menu: some View {
        if row.target == nil, row.isMentioned, row.relationTypes.isEmpty {
            Menu {
                ForEach(catalog.creatableTypes, id: \.self) { type in
                    Button(catalog.singularTitle(of: type)) {
                        create(row.name, type)
                    }
                }
            } label: {
                captionLabel
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
        } else {
            Menu {
                if row.isMentioned {
                    Toggle(String(localized: "Mentioned only"), isOn: binding(for: nil))
                }
                ForEach(Connections.relationTypes, id: \.self) { type in
                    Toggle(DisplayText.relation(type), isOn: binding(for: type))
                }
                if !row.isMentioned {
                    Divider()
                    Button("Remove Relation", role: .destructive) {
                        set(nil)
                    }
                }
            } label: {
                captionLabel
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }

    private var captionLabel: some View {
        HStack(spacing: 4) {
            Text(caption)
                .lineLimit(1)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 8, weight: .semibold))
        }
        .font(.callout)
        .foregroundStyle(Palette.textTertiary)
    }

    private func binding(for type: RelationType?) -> Binding<Bool> {
        Binding(
            get: {
                if let type {
                    return row.relationTypes.contains(type)
                }
                return row.relationTypes.isEmpty
            },
            set: { isOn in
                if isOn {
                    set(type)
                }
            }
        )
    }

    private func set(_ type: RelationType?) {
        Task {
            await editor.setRelation(to: row.id, as: type)
        }
    }
}
