import PlecCore
import SwiftUI

struct KanbanBoardView: View {
    static let laneWidth: CGFloat = 256

    let type: ObjectType
    let items: [ObjectSummary]
    @Environment(AppModel.self) private var model
    @State private var edits = PendingEdits()
    @State private var targetedLane: String?

    var body: some View {
        if let field = model.kanbanField(for: type) {
            let fields = model.fields(for: type)
            let lanes = KanbanGrouping.lanes(for: items, by: field) { edits.value(of: field.name, in: $0) }
            let groupable = model.groupableFields(for: type)
            VStack(spacing: 0) {
                if groupable.count > 1 {
                    groupBar(current: field, options: groupable)
                }
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(lanes) { lane in
                            laneView(lane, field: field, fields: fields, lanes: lanes)
                        }
                    }
                    .padding(12)
                    .frame(maxHeight: .infinity, alignment: .top)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(String(localized: "Kanban"))
        }
    }

    private func groupBar(current: TypeField, options: [TypeField]) -> some View {
        HStack(spacing: 6) {
            Text("Group by")
                .foregroundStyle(Palette.textTertiary)
            Menu {
                Picker(
                    String(localized: "Group by"),
                    selection: Binding(
                        get: { current.name },
                        set: { name in
                            if let chosen = options.first(where: { $0.name == name }) {
                                withAnimation(Motion.gentle) {
                                    model.group(type, by: chosen)
                                }
                            }
                        }
                    )
                ) {
                    ForEach(options) { option in
                        Text(option.label).tag(option.name)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                HStack(spacing: 4) {
                    Text(current.label)
                        .foregroundStyle(Palette.textSecondary)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(Palette.textTertiary)
                }
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(String(localized: "Group by"))
            .accessibilityValue(current.label)
            Spacer(minLength: 0)
        }
        .font(.system(size: 12))
        .padding(.horizontal, 16)
        .padding(.top, 10)
    }

    private func laneView(_ lane: KanbanLane, field: TypeField, fields: [TypeField], lanes: [KanbanLane]) -> some View {
        let isTargeted = targetedLane == lane.id
        let shape = RoundedRectangle(cornerRadius: Metrics.cornerLarge, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                if let value = lane.value {
                    ChoiceGlyph(fieldName: field.name, value: value)
                        .font(.system(size: 12))
                }
                Text(lane.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(lane.value == nil ? Palette.textSecondary : Palette.textPrimary)
                    .lineLimit(1)
                Text(verbatim: "\(lane.items.count)")
                    .font(.system(size: 11.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(Palette.textTertiary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 8)
            ScrollView(.vertical) {
                LazyVStack(spacing: 8) {
                    ForEach(lane.items, id: \.id) { summary in
                        card(summary, in: lane, field: field, fields: fields, lanes: lanes)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 10)
            }
        }
        .frame(width: Self.laneWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(shape.fill(isTargeted ? Color.accentColor.opacity(0.1) : Palette.hover))
        .overlay(shape.strokeBorder(isTargeted ? Color.accentColor.opacity(0.55) : Palette.line, lineWidth: 1))
        .contentShape(shape)
        .dropDestination(for: ObjectDragPayload.self) { payloads, _ in
            drop(payloads, into: lane, field: field)
        } isTargeted: { targeted in
            if targeted {
                targetedLane = lane.id
            } else if targetedLane == lane.id {
                targetedLane = nil
            }
        }
        .animation(Motion.quick, value: isTargeted)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(lane.title)
    }

    private func card(
        _ summary: ObjectSummary,
        in lane: KanbanLane,
        field: TypeField,
        fields: [TypeField],
        lanes: [KanbanLane]
    ) -> some View {
        KanbanCardView(
            summary: summary,
            details: KanbanGrouping.cardDetails(of: summary, fields: fields, groupedBy: field) { name in
                edits.value(of: name, in: summary)
            },
            isOpen: model.selectedObjectID == summary.id,
            viewers: model.sync.viewers(of: summary.id),
            moveTargets: lanes.filter { $0.id != lane.id },
            onOpen: {
                model.selectedObjectID = summary.id
            },
            onMove: { target in
                move(summary, to: target, field: field)
            },
            onTrash: {
                Task {
                    await model.trashObject(id: summary.id)
                }
            }
        )
    }

    private func drop(_ payloads: [ObjectDragPayload], into lane: KanbanLane, field: TypeField) -> Bool {
        let moving = payloads.compactMap { payload in
            items.first { $0.id == payload.id }
        }
        guard !moving.isEmpty else {
            return false
        }
        for summary in moving {
            move(summary, to: lane, field: field)
        }
        return true
    }

    private func move(_ summary: ObjectSummary, to lane: KanbanLane, field: TypeField) {
        let edit = ObjectEdit.field(field.name, KanbanGrouping.fieldValue(forLane: lane.value, in: field))
        guard edits.changes(edit, in: summary) else {
            return
        }
        let edits = edits
        let model = model
        Task {
            await edits.perform(edit, on: summary, using: model)
        }
    }
}

struct KanbanCardView: View {
    let summary: ObjectSummary
    let details: [CardDetail]
    let isOpen: Bool
    let viewers: [ObjectViewer]
    let moveTargets: [KanbanLane]
    let onOpen: () -> Void
    let onMove: (KanbanLane) -> Void
    let onTrash: () -> Void
    @State private var isHovered = false

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Metrics.cornerMedium, style: .continuous)
    }

    private var stroke: Color {
        if isOpen {
            return Color.accentColor.opacity(0.75)
        }
        return isHovered ? Palette.lineStrong : Palette.line
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .top, spacing: 6) {
                Text(summary.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                ViewerAvatars(viewers: viewers, size: 14)
            }
            ForEach(details) { detail in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(detail.label)
                        .foregroundStyle(Palette.textTertiary)
                        .lineLimit(1)
                        .fixedSize()
                    Text(detail.value)
                        .foregroundStyle(Palette.textSecondary)
                        .lineLimit(1)
                }
                .font(.system(size: 11.5))
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.raised.opacity(0.92), in: shape)
        .overlay(shape.strokeBorder(stroke, lineWidth: 1))
        .contentShape(shape)
        .onHover { hovering in
            isHovered = hovering
        }
        .onTapGesture(perform: onOpen)
        .draggable(summary.dragPayload)
        .contextMenu {
            if !moveTargets.isEmpty {
                Menu("Move to") {
                    ForEach(moveTargets) { lane in
                        Button(lane.title) {
                            onMove(lane)
                        }
                    }
                }
                Divider()
            }
            Button("Move to Trash", role: .destructive, action: onTrash)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAddTraits(isOpen ? .isSelected : [])
    }
}
