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
        VStack(alignment: .leading, spacing: 8) {
            ForEach(visibleSpecs, id: \.name) { spec in
                PropertyRow(title: DisplayText.fieldName(spec.name), symbol: DisplayText.fieldSymbol(spec.name)) {
                    value(for: spec)
                }
            }
            if editor.specs.contains(where: { $0.name == "pdf" }) {
                PropertyRow(title: DisplayText.fieldName("pdf"), symbol: DisplayText.fieldSymbol("pdf")) {
                    PDFControls(editor: editor)
                }
            }
            PropertyRow(title: String(localized: "Tags"), symbol: DisplayText.fieldSymbol("tags")) {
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
        case .list:
            TokenField(
                values: editor.list(spec.name),
                placeholder: String(localized: "Add"),
                prefix: "",
                suggestions: spec.name == "directions" ? directionTitles : [],
                onChange: { editor.setList(spec.name, to: $0) }
            )
        case .integer:
            TextField(
                "",
                text: Binding(
                    get: { editor.integerText(spec.name) },
                    set: { editor.setInteger(spec.name, to: $0) }
                ),
                prompt: Text("Empty").foregroundStyle(.tertiary)
            )
            .textFieldStyle(.plain)
            .monospacedDigit()
            .frame(maxWidth: 90, alignment: .leading)
        case .longText:
            TextField(
                "",
                text: Binding(
                    get: { editor.text(spec.name) },
                    set: { editor.setText(spec.name, to: $0) }
                ),
                prompt: Text("Empty").foregroundStyle(.tertiary),
                axis: .vertical
            )
            .textFieldStyle(.plain)
            .lineLimit(1...10)
            .foregroundStyle(.secondary)
        case .text:
            HStack(spacing: 6) {
                TextField(
                    "",
                    text: Binding(
                        get: { editor.text(spec.name) },
                        set: { editor.setText(spec.name, to: $0) }
                    ),
                    prompt: Text("Empty").foregroundStyle(.tertiary)
                )
                .textFieldStyle(.plain)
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

struct PropertyRow<Content: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Palette.textTertiary)
                    .frame(width: 16)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(width: 124, alignment: .leading)
            content
                .font(.callout)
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
    let onChange: ([String]) -> Void
    @State private var draft = ""

    private var remainingSuggestions: [String] {
        suggestions.filter { suggestion in
            !values.contains { $0.caseInsensitiveCompare(suggestion) == .orderedSame }
        }
    }

    var body: some View {
        FlowLayout(spacing: 6) {
            ForEach(values, id: \.self) { value in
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
                .font(.callout)
                .padding(.leading, 9)
                .padding(.trailing, 7)
                .padding(.vertical, 3)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
            TextField("", text: $draft, prompt: Text(placeholder).foregroundStyle(.tertiary))
                .textFieldStyle(.plain)
                .frame(width: 110)
                .onSubmit(commitDraft)
                .onChange(of: draft) { _, typed in
                    if typed.hasSuffix(",") {
                        commitDraft()
                    }
                }
            if !remainingSuggestions.isEmpty {
                Menu {
                    ForEach(remainingSuggestions, id: \.self) { suggestion in
                        Button(suggestion) {
                            onChange(values + [suggestion])
                        }
                    }
                } label: {
                    Image(systemName: "chevron.down.circle")
                        .foregroundStyle(.tertiary)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("Choose from existing")
            }
        }
    }

    private func commitDraft() {
        let cleaned = draft
            .trimmingCharacters(in: CharacterSet(charactersIn: ",#").union(.whitespaces))
        draft = ""
        guard !cleaned.isEmpty,
            !values.contains(where: { $0.caseInsensitiveCompare(cleaned) == .orderedSame })
        else {
            return
        }
        withAnimation(Motion.quick) {
            onChange(values + [cleaned])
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
