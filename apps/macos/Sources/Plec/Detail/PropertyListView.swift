import PlecCore
import SwiftUI

struct PropertyListView: View {
    let editor: ObjectEditorModel
    @Environment(AppModel.self) private var model
    @State private var directionTitles: [String] = []
    @State private var listSuggestions: [String: [String]] = [:]

    private var visibleSpecs: [TypeField] {
        editor.propertySpecs.filter { !$0.isAttachment }
    }

    private var hasAttachment: Bool {
        editor.specs.contains { $0.isAttachment }
    }

    private struct ReloadKey: Hashable {
        let version: Int
        let fields: [String]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(visibleSpecs) { field in
                PropertyRow(title: field.label, help: DisplayText.fieldHelp(field.name)) {
                    value(for: field)
                }
            }
            if hasAttachment {
                PropertyRow(title: DisplayText.fieldName("pdf")) {
                    PDFControls(editor: editor)
                }
            }
            PropertyRow(title: String(localized: "Tags"), help: DisplayText.fieldHelp("tags")) {
                TokenField(
                    values: editor.tags,
                    placeholder: String(localized: "Add tag"),
                    prefix: "#",
                    suggestions: model.tags.map(\.tag),
                    onChange: { editor.tags = $0 }
                )
            }
        }
        .task(id: ReloadKey(version: model.objectsVersion, fields: editor.specs.map(\.name))) {
            await loadDirections()
            await loadListSuggestions()
        }
    }

    private func loadDirections() async {
        guard let client = model.client, editor.specs.contains(where: { $0.name == "directions" && $0.kind == .list }),
            model.typeCatalog.contains(.direction)
        else {
            return
        }
        let query = ListQuery(
            objectType: .direction,
            direction: nil,
            tag: nil,
            status: nil,
            stance: nil,
            sort: .title,
            descending: false,
            limit: 0,
            offset: 0
        )
        let page = try? await client.perform { try $0.listObjects(query: query) }
        directionTitles = page?.items.map(\.title) ?? []
    }

    private func loadListSuggestions() async {
        let names = editor.specs.filter { $0.kind == .list && !PropertyListView.isDirections($0) }.map(\.name)
        guard let client = model.client, let type = editor.detail?.objectType, !names.isEmpty else {
            return
        }
        let query = ListQuery(
            objectType: type,
            direction: nil,
            tag: nil,
            status: nil,
            stance: nil,
            sort: .title,
            descending: false,
            limit: 0,
            offset: 0
        )
        guard let page = try? await client.perform({ try $0.listObjects(query: query) }) else {
            return
        }
        var found: [String: [String]] = [:]
        for name in names {
            var seen: Set<String> = []
            found[name] = page.items
                .flatMap { FieldDisplay.list(of: $0.fields.value(named: name)) }
                .filter { seen.insert($0.lowercased()).inserted }
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        }
        listSuggestions = found
    }

    private static func isDirections(_ field: TypeField) -> Bool {
        field.name == "directions" && field.isBuiltin
    }

    @ViewBuilder
    private func value(for field: TypeField) -> some View {
        switch field.kind {
        case .choice:
            ChoiceChips(
                fieldName: field.name,
                choices: field.choices,
                selected: editor.text(field.name),
                isOptional: field.defaultChoice == nil,
                label: field.label(forChoice:),
                onSelect: { editor.setChoice(field.name, to: $0) }
            )
        case .list where Self.isDirections(field) && model.typeCatalog.contains(.direction):
            TokenField(
                values: editor.list(field.name),
                placeholder: String(localized: "Add direction"),
                prefix: "",
                suggestions: directionTitles,
                createLabel: { String(localized: "Create direction “\($0)”") },
                onChange: { editor.setList(field.name, to: $0) },
                onCreate: { title in
                    Task {
                        await editor.fileUnderNewDirection(named: title)
                    }
                }
            )
        case .list:
            TokenField(
                values: editor.list(field.name),
                placeholder: String(localized: "Add"),
                prefix: "",
                suggestions: listSuggestions[field.name] ?? [],
                onChange: { editor.setList(field.name, to: $0) }
            )
        case .integer:
            ValueField(
                label: field.label,
                text: Binding(
                    get: { editor.integerText(field.name) },
                    set: { editor.setInteger(field.name, to: $0) }
                )
            )
            .monospacedDigit()
            .frame(maxWidth: 90, alignment: .leading)
        case .number:
            NumberValueField(
                label: field.label,
                value: editor.number(field.name),
                onCommit: { editor.setValue(field.name, to: $0.map { .number(value: $0) }) }
            )
            .frame(maxWidth: 140, alignment: .leading)
        case .date:
            DateValueField(
                label: field.label,
                value: editor.date(field.name),
                onCommit: { editor.setValue(field.name, to: $0.map { .date(value: $0) }) }
            )
        case .checkbox:
            Toggle(
                field.label,
                isOn: Binding(
                    get: { editor.isChecked(field.name) },
                    set: { editor.setValue(field.name, to: .bool(value: $0)) }
                )
            )
            .toggleStyle(.checkbox)
            .labelsHidden()
        case .url:
            URLValueField(
                label: field.label,
                text: Binding(
                    get: { editor.text(field.name) },
                    set: { editor.setText(field.name, to: $0) }
                )
            )
        case .longText:
            ValueField(
                label: field.label,
                text: Binding(
                    get: { editor.text(field.name) },
                    set: { editor.setText(field.name, to: $0) }
                ),
                axis: .vertical
            )
            .lineLimit(1...10)
        case .text:
            if field.name == "url" {
                URLValueField(
                    label: field.label,
                    text: Binding(
                        get: { editor.text(field.name) },
                        set: { editor.setText(field.name, to: $0) }
                    )
                )
            } else {
                ValueField(
                    label: field.label,
                    text: Binding(
                        get: { editor.text(field.name) },
                        set: { editor.setText(field.name, to: $0) }
                    )
                )
            }
        }
    }
}

struct ValueField: View {
    let label: String
    @Binding var text: String
    var axis: Axis = .horizontal

    var body: some View {
        TextField(label, text: $text, prompt: Text(verbatim: ""), axis: axis)
            .textFieldStyle(.plain)
            .labelsHidden()
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text("Empty")
                        .foregroundStyle(Palette.textTertiary.opacity(0.6))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }
}

struct PropertyRow<Content: View>: View {
    static var labelWidth: CGFloat {
        112
    }

    let title: String
    var help: String?
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title)
                .font(.callout)
                .foregroundStyle(Palette.textTertiary)
                .lineLimit(1)
                .frame(width: Self.labelWidth, alignment: .leading)
                .help(help ?? title)
            content
                .font(.callout)
                .foregroundStyle(Palette.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct ChoiceChips: View {
    let fieldName: String
    let choices: [String]
    let selected: String
    let isOptional: Bool
    var label: (String) -> String = DisplayText.choice
    let onSelect: (String?) -> Void

    private func tint(for choice: String) -> Color {
        switch choice {
        case "supports", "read", "tested": Color("StanceSupports")
        case "contradicts": Color("StanceContradicts")
        case "reading", "developing": Color("TypeIdea")
        default: .accentColor
        }
    }

    var body: some View {
        FlowLayout(spacing: 6) {
            ForEach(choices, id: \.self) { choice in
                Button {
                    withAnimation(Motion.quick) {
                        onSelect(choice == selected && isOptional ? nil : choice)
                    }
                } label: {
                    Chip(
                        text: label(choice),
                        tint: tint(for: choice),
                        isSelected: choice == selected
                    )
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(choice == selected ? .isSelected : [])
            }
        }
    }
}

struct TokenField: View {
    let values: [String]
    let placeholder: String
    let prefix: String
    let suggestions: [String]
    var createLabel: ((String) -> String)?
    let onChange: ([String]) -> Void
    var onCreate: ((String) -> Void)?
    @State private var draft = ""
    @State private var highlighted: Int?
    @State private var listIsHovered = false
    @FocusState private var isFocused: Bool

    private var entries: [TokenSuggestion] {
        TokenSuggestions.entries(
            typed: draft,
            candidates: suggestions,
            chosen: values,
            createsMissing: onCreate != nil
        )
    }

    private var shownEntries: [TokenSuggestion] {
        guard isFocused || listIsHovered else {
            return []
        }
        let found = entries
        if found.count == 1, case .add = found[0] {
            return []
        }
        return found
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            FlowLayout(spacing: 6) {
                ForEach(values, id: \.self) { value in
                    token(value)
                }
                input
            }
            let shown = shownEntries
            if !shown.isEmpty {
                suggestionList(shown)
            }
        }
    }

    private func token(_ value: String) -> some View {
        HStack(spacing: 4) {
            Text(prefix + value)
                .lineLimit(1)
            Button {
                withAnimation(Motion.quick) {
                    onChange(values.filter { $0 != value })
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.tertiary)
            .accessibilityLabel("Remove \(value)")
        }
        .padding(.leading, 8)
        .padding(.trailing, 6)
        .padding(.vertical, 2)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }

    private var input: some View {
        HStack(spacing: 5) {
            if draft.isEmpty, !isFocused {
                Image(systemName: "plus")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Palette.textTertiary.opacity(0.7))
                    .accessibilityHidden(true)
            }
            TextField(placeholder, text: $draft, prompt: Text(verbatim: ""))
                .textFieldStyle(.plain)
                .labelsHidden()
                .focused($isFocused)
                .frame(width: 150)
                .overlay(alignment: .leading) {
                    if draft.isEmpty {
                        Text(placeholder)
                            .foregroundStyle(Palette.textTertiary.opacity(0.7))
                            .lineLimit(1)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .onSubmit {
                    pick(currentEntry)
                }
                .onKeyPress(.downArrow) {
                    move(by: 1)
                }
                .onKeyPress(.upArrow) {
                    move(by: -1)
                }
                .onKeyPress(.escape) {
                    guard !draft.isEmpty || highlighted != nil else {
                        return .ignored
                    }
                    draft = ""
                    highlighted = nil
                    return .handled
                }
                .onKeyPress(.delete) {
                    guard draft.isEmpty, let last = values.last else {
                        return .ignored
                    }
                    withAnimation(Motion.quick) {
                        onChange(values.filter { $0 != last })
                    }
                    return .handled
                }
                .onChange(of: draft) { _, typed in
                    highlighted = typed.trimmingCharacters(in: .whitespaces).isEmpty ? nil : 0
                    if typed.hasSuffix(",") {
                        commitTyped()
                    }
                }
        }
    }

    private var currentEntry: TokenSuggestion? {
        let found = entries
        guard let highlighted, found.indices.contains(highlighted) else {
            return nil
        }
        return found[highlighted]
    }

    private func move(by delta: Int) -> KeyPress.Result {
        let count = shownEntries.count
        guard count > 0 else {
            return .ignored
        }
        let start = highlighted ?? (delta > 0 ? -1 : count)
        highlighted = (start + delta + count) % count
        return .handled
    }

    private func commitTyped() {
        let typed = draft.trimmingCharacters(in: CharacterSet(charactersIn: ",#").union(.whitespaces))
        guard !typed.isEmpty else {
            draft = ""
            return
        }
        let resolved = TokenSuggestions.resolve(typed, candidates: suggestions)
        let isKnown = suggestions.contains { TokenSuggestions.same($0, resolved) }
        pick(onCreate != nil && !isKnown ? .create(resolved) : .existing(resolved))
    }

    private func pick(_ entry: TokenSuggestion?) {
        guard let entry else {
            return
        }
        draft = ""
        highlighted = nil
        let value = entry.value.trimmingCharacters(in: CharacterSet(charactersIn: "#").union(.whitespaces))
        guard !value.isEmpty, !values.contains(where: { TokenSuggestions.same($0, value) }) else {
            return
        }
        withAnimation(Motion.quick) {
            if case .create = entry, let onCreate {
                onCreate(value)
            } else {
                onChange(values + [value])
            }
        }
    }

    private func suggestionList(_ shown: [TokenSuggestion]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(shown.enumerated()), id: \.element) { index, entry in
                Button {
                    pick(entry)
                } label: {
                    HStack(spacing: 7) {
                        if case .create = entry {
                            Image(systemName: "plus")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Palette.textSecondary)
                        }
                        Text(label(for: entry))
                            .lineLimit(1)
                            .foregroundStyle(Palette.textPrimary)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(
                        index == highlighted ? Color.accentColor.opacity(0.18) : Color.clear,
                        in: RoundedRectangle(cornerRadius: Metrics.cornerSmall, style: .continuous)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .frame(maxWidth: 300, alignment: .leading)
        .background(Palette.raised, in: RoundedRectangle(cornerRadius: Metrics.cornerMedium, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Metrics.cornerMedium, style: .continuous)
                .strokeBorder(Palette.line, lineWidth: 1)
        )
        .onHover { hovering in
            listIsHovered = hovering
        }
    }

    private func label(for entry: TokenSuggestion) -> String {
        switch entry {
        case .existing(let value): prefix + value
        case .create(let value): createLabel?(value) ?? value
        case .add(let value): String(localized: "Add “\(prefix + value)”")
        }
    }
}

struct PDFControls: View {
    let editor: ObjectEditorModel
    @Environment(AppModel.self) private var model

    private var isDownloading: Bool {
        model.pdfDownloads.state(for: editor.objectID)?.isActive == true
    }

    var body: some View {
        HStack(spacing: 8) {
            if let attachment = editor.attachmentURL() {
                ReadPaperButton(objectID: editor.objectID)
                Button("Open PDF") {
                    NSWorkspace.shared.open(attachment)
                }
                Text(attachment.lastPathComponent)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            } else if editor.text("arxiv_id").isEmpty {
                Text("No file")
                    .foregroundStyle(.tertiary)
            } else if isDownloading {
                ProgressView()
                    .controlSize(.small)
                Text("Downloading…")
                    .foregroundStyle(.secondary)
            } else {
                Button("Download PDF") {
                    model.fetchPDFs(of: [editor.objectID])
                }
            }
        }
        .controlSize(.small)
    }
}
