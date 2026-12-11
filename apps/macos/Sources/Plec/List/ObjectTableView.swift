import PlecCore
import SwiftUI

struct ObjectTableView: View {
    let type: ObjectType
    let items: [ObjectSummary]
    let allItems: [ObjectSummary]
    @Environment(AppModel.self) private var model
    @State private var edits = PendingEdits()
    @State private var highlighted: String?
    @State private var editing: TableCellAddress?
    @State private var availableWidth: CGFloat = 0
    @FocusState private var isFocused: Bool

    var body: some View {
        let settings = model.listViews.settings(inSpace: model.vaultPath, type: type)
        let allColumns = TableColumns.all(for: model.fields(for: type))
        let columns = TableColumns.visible(allColumns, hiding: settings.hiddenColumns)
        let sort = settings.sort ?? .byTitle
        let rows = TableSorting.sorted(items, by: sort, in: allColumns)
        let widths = TableLayout.widths(for: columns, available: availableWidth)
        ScrollView(.horizontal) {
            VStack(spacing: 0) {
                TableHeaderView(
                    columns: columns,
                    allColumns: allColumns,
                    widths: widths,
                    sort: sort,
                    hidden: settings.hiddenColumns,
                    onSort: { id in
                        update { $0.sort = sort.choosing(id) }
                    },
                    onSetVisible: setVisible,
                    onShowAll: {
                        update { $0.hiddenColumns = [] }
                    }
                )
                Hairline()
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        LazyVStack(spacing: 0) {
                            ForEach(rows, id: \.id) { summary in
                                row(summary, columns: columns, widths: widths)
                                    .id(summary.id)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .onChange(of: highlighted) { _, id in
                        if let id {
                            proxy.scrollTo(id)
                        }
                    }
                }
            }
            .frame(width: widths.total, alignment: .leading)
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            availableWidth = width
        }
        .focusable()
        .focused($isFocused)
        .focusEffectDisabled()
        .onKeyPress(.upArrow) {
            move(by: -1, in: rows)
        }
        .onKeyPress(.downArrow) {
            move(by: 1, in: rows)
        }
        .onKeyPress(.return) {
            openHighlighted()
        }
        .onKeyPress(.escape) {
            closeDetail()
        }
        .onAppear {
            highlighted = model.selectedObjectID
        }
        .onChange(of: model.selectedObjectID) { _, id in
            if let id {
                highlighted = id
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "Table"))
    }

    private func row(_ summary: ObjectSummary, columns: [TableColumnSpec], widths: TableWidths) -> some View {
        TableRowView(
            summary: summary,
            columns: columns,
            widths: widths,
            isHighlighted: highlighted == summary.id,
            isOpen: model.selectedObjectID == summary.id,
            isFocused: isFocused,
            onSelect: { select(summary) },
            onTrash: {
                Task {
                    await model.trashObject(id: summary.id)
                }
            }
        ) { column in
            cell(column, of: summary)
        }
    }

    @ViewBuilder
    private func cell(_ column: TableColumnSpec, of summary: ObjectSummary) -> some View {
        let address = TableCellAddress(row: summary.id, column: column.id)
        switch column.content {
        case .title:
            HStack(spacing: 6) {
                Text(summary.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                ViewerAvatars(viewers: model.sync.viewers(of: summary.id), size: 14)
            }
            .padding(.horizontal, TableLayout.cellPadding)
            .frame(maxHeight: .infinity)
            .help(summary.title)
        case .field(let field):
            FieldCell(
                field: field,
                value: edits.value(of: field.name, in: summary),
                isEditing: editing == address,
                suggestions: editing == address ? suggestions(for: field) : [],
                onBeginEditing: { begin(address) },
                onEndEditing: { end(address) },
                onCommit: { commit(.field(field.name, $0), on: summary) }
            )
        case .tags:
            ListValueCell(
                label: column.title,
                values: edits.tags(of: summary),
                prefix: "#",
                placeholder: String(localized: "Add tag"),
                suggestions: editing == address ? model.tags.map(\.tag) : [],
                isEditing: editing == address,
                onBeginEditing: { begin(address) },
                onEndEditing: { end(address) },
                onFinish: { commit(.tags($0), on: summary) }
            )
        case .updated:
            CellText(text: UpdatedStamp.display(summary.updated), style: Palette.textTertiary)
        }
    }

    private func suggestions(for field: TypeField) -> [String] {
        var seen: Set<String> = []
        var found: [String] = []
        for item in allItems {
            for value in FieldDisplay.list(of: item.fields.value(named: field.name))
            where seen.insert(value.lowercased()).inserted {
                found.append(value)
            }
        }
        return found.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private func select(_ summary: ObjectSummary) {
        highlighted = summary.id
        if model.selectedObjectID != summary.id {
            model.selectedObjectID = summary.id
        }
        if editing == nil {
            isFocused = true
        }
    }

    private func begin(_ address: TableCellAddress) {
        highlighted = address.row
        editing = address
    }

    private func end(_ address: TableCellAddress) {
        if editing == address {
            editing = nil
            isFocused = true
        }
    }

    private func commit(_ edit: ObjectEdit, on summary: ObjectSummary) {
        guard edits.changes(edit, in: summary) else {
            return
        }
        let edits = edits
        let model = model
        Task {
            await edits.perform(edit, on: summary, using: model)
        }
    }

    private func update(_ change: (inout ListViewSettings) -> Void) {
        model.listViews.update(inSpace: model.vaultPath, type: type, change)
    }

    private func setVisible(_ id: String, _ isVisible: Bool) {
        update { settings in
            if isVisible {
                settings.hiddenColumns.remove(id)
            } else {
                settings.hiddenColumns.insert(id)
            }
        }
    }

    private func move(by offset: Int, in rows: [ObjectSummary]) -> KeyPress.Result {
        guard editing == nil else {
            return .ignored
        }
        highlighted = TableNavigation.move(from: highlighted, by: offset, in: rows.map(\.id))
        return .handled
    }

    private func openHighlighted() -> KeyPress.Result {
        guard editing == nil, let highlighted else {
            return .ignored
        }
        model.selectedObjectID = highlighted
        return .handled
    }

    private func closeDetail() -> KeyPress.Result {
        guard editing == nil, model.selectedObjectID != nil else {
            return .ignored
        }
        model.selectedObjectID = nil
        return .handled
    }
}

struct TableRowView<Cell: View>: View {
    let summary: ObjectSummary
    let columns: [TableColumnSpec]
    let widths: TableWidths
    let isHighlighted: Bool
    let isOpen: Bool
    let isFocused: Bool
    let onSelect: () -> Void
    let onTrash: () -> Void
    @ViewBuilder let cell: (TableColumnSpec) -> Cell
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 0) {
            ForEach(columns) { column in
                cell(column)
                    .frame(width: widths[column.id], alignment: .leading)
            }
        }
        .frame(height: TableLayout.rowHeight)
        .padding(.horizontal, TableLayout.rowInset)
        .background {
            RoundedRectangle(cornerRadius: Metrics.cornerSmall, style: .continuous)
                .fill(fill)
                .padding(.horizontal, 4)
        }
        .overlay(alignment: .bottom) {
            if !isHighlighted {
                Rectangle()
                    .fill(Palette.line)
                    .frame(height: 1)
                    .padding(.horizontal, TableLayout.rowInset + 4)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovered = hovering
        }
        .simultaneousGesture(
            TapGesture().onEnded {
                onSelect()
            }
        )
        .draggable(summary.dragPayload)
        .contextMenu {
            Button("Move to Trash", role: .destructive, action: onTrash)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(summary.title)
        .accessibilityAddTraits(isHighlighted ? .isSelected : [])
    }

    private var fill: Color {
        if isHighlighted {
            return Color.accentColor.opacity(isFocused ? 0.22 : 0.13)
        }
        if isOpen {
            return Palette.selection
        }
        if isHovered {
            return Palette.hover
        }
        return .clear
    }
}

struct TableHeaderView: View {
    let columns: [TableColumnSpec]
    let allColumns: [TableColumnSpec]
    let widths: TableWidths
    let sort: TableSort
    let hidden: Set<String>
    let onSort: (String) -> Void
    let onSetVisible: (String, Bool) -> Void
    let onShowAll: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(columns) { column in
                header(column)
            }
        }
        .font(.system(size: 11.5, weight: .medium))
        .padding(.horizontal, TableLayout.rowInset)
        .contentShape(Rectangle())
        .contextMenu {
            ForEach(allColumns.filter(\.isHideable)) { column in
                Toggle(
                    column.title,
                    isOn: Binding(
                        get: { !hidden.contains(column.id) },
                        set: { onSetVisible(column.id, $0) }
                    )
                )
            }
            if !hidden.isEmpty {
                Divider()
                Button("Show All Columns", action: onShowAll)
            }
        }
    }

    private func header(_ column: TableColumnSpec) -> some View {
        let isSorted = sort.column == column.id
        return Button {
            onSort(column.id)
        } label: {
            HStack(spacing: 4) {
                Text(column.title)
                    .lineLimit(1)
                if isSorted {
                    Image(systemName: sort.ascending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .accessibilityHidden(true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, TableLayout.cellPadding)
            .frame(width: widths[column.id], height: TableLayout.headerHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(isSorted ? Palette.textSecondary : Palette.textTertiary)
        .accessibilityAddTraits(.isHeader)
        .accessibilityValue(
            isSorted
                ? (sort.ascending ? String(localized: "Sorted ascending") : String(localized: "Sorted descending"))
                : ""
        )
    }
}
