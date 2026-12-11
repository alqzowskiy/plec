import PlecCore
import SwiftUI

struct PropertyListView: View {
    let editor: ObjectEditorModel
    @Environment(AppModel.self) private var model
    @State private var directionTitles: [String] = []

    private var visibleSpecs: [FieldSpec] {
        editor.propertySpecs.filter { $0.name != "pdf" }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(visibleSpecs, id: \.name) { spec in
                PropertyRow(title: DisplayText.fieldName(spec.name), help: DisplayText.fieldHelp(spec.name)) {
                    value(for: spec)
                }
            }
            if editor.specs.contains(where: { $0.name == "pdf" }) {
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
        .task(id: model.objectsVersion) {
            await loadDirections()
        }
    }

    private func loadDirections() async {
        guard let client = model.client, editor.specs.contains(where: { $0.name == "directions" })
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

    @ViewBuilder
    private func value(for spec: FieldSpec) -> some View {
        switch spec.kind {
        case .choice:
            ChoiceChips(
                fieldName: spec.name,
                choices: spec.choices,
                selected: editor.text(spec.name),
                isOptional: spec.defaultChoice == nil,
                onSelect: { editor.setChoice(spec.name, to: $0) }
            )
        case .list where spec.name == "directions":
            TokenField(
                values: editor.list(spec.name),
                placeholder: String(localized: "Add direction"),
                prefix: "",
                suggestions: directionTitles,
                createLabel: { String(localized: "Create direction “\($0)”") },
                onChange: { editor.setList(spec.name, to: $0) },
                onCreate: { title in
                    Task {
                        await editor.fileUnderNewDirection(named: title)
                    }
                }
            )
        case .list:
            TokenField(
                values: editor.list(spec.name),
                placeholder: String(localized: "Add"),
                prefix: "",
                suggestions: [],
                onChange: { editor.setList(spec.name, to: $0) }
            )
        case .integer:
            ValueField(
                label: DisplayText.fieldName(spec.name),
                text: Binding(
                    get: { editor.integerText(spec.name) },
                    set: { editor.setInteger(spec.name, to: $0) }
                )
            )
            .monospacedDigit()
            .frame(maxWidth: 90, alignment: .leading)
        case .longText:
            ValueField(
                label: DisplayText.fieldName(spec.name),
                text: Binding(
                    get: { editor.text(spec.name) },
                    set: { editor.setText(spec.name, to: $0) }
                ),
                axis: .vertical
            )
            .lineLimit(1...10)
        case .text, .url, .number, .date, .checkbox:
            HStack(spacing: 6) {
                ValueField(
                    label: DisplayText.fieldName(spec.name),
                    text: Binding(
                        get: { editor.text(spec.name) },
                        set: { editor.setText(spec.name, to: $0) }
                    )
                )
                if spec.name == "url", let url = URL(string: editor.text("url")), url.scheme != nil {
                    Link(destination: url) {
                        Image(systemName: "arrow.up.right.square")
                    }
                    .help("Open Link")
                    .accessibilityLabel("Open Link")
                }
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
                        text: DisplayText.choice(choice),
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
