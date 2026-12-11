import PlecCore
import SwiftUI

struct SymbolGrid: View {
    let selected: String
    let tint: Color
    let onPick: (String) -> Void

    private let columns = Array(repeating: GridItem(.fixed(28), spacing: 4), count: 8)

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 4) {
            ForEach(TypeSymbol.curated, id: \.self) { symbol in
                let isSelected = symbol == selected
                Button {
                    onPick(symbol)
                } label: {
                    Image(systemName: symbol)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(isSelected ? tint : Palette.textSecondary)
                        .frame(width: 28, height: 26)
                        .background(
                            isSelected ? tint.opacity(0.16) : Color.clear,
                            in: RoundedRectangle(cornerRadius: Metrics.cornerSmall, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: Metrics.cornerSmall, style: .continuous)
                                .strokeBorder(isSelected ? tint.opacity(0.5) : Color.clear, lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(Text(verbatim: symbol))
                .accessibilityLabel(Text(verbatim: symbol))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }
}

struct ColorSwatches: View {
    let selected: TypeColor
    let onPick: (TypeColor) -> Void

    var body: some View {
        HStack(spacing: 7) {
            ForEach(TypePalette.colors, id: \.self) { color in
                let isSelected = color == selected
                Button {
                    onPick(color)
                } label: {
                    Circle()
                        .fill(TypePalette.tint(color))
                        .frame(width: 16, height: 16)
                        .padding(3)
                        .overlay(
                            Circle()
                                .strokeBorder(isSelected ? TypePalette.tint(color) : Color.clear, lineWidth: 1.5)
                        )
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(TypePalette.name(color))
                .accessibilityLabel(TypePalette.name(color))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }
}

struct AddTabSheet: View {
    let onAdded: (ObjectType) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var draft = TabDraft()
    @State private var failure: String?
    @State private var isAdding = false
    @FocusState private var nameIsFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add Tab")
                .font(.headline)
            AddTabForm(draft: $draft, nameIsFocused: $nameIsFocused)
            if let failure {
                Text(failure)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("Add Tab", action: add)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!draft.isComplete || isAdding)
            }
        }
        .padding(20)
        .frame(width: 400)
        .onAppear {
            nameIsFocused = true
        }
    }

    private func add() {
        guard draft.isComplete else {
            return
        }
        isAdding = true
        let draft = draft
        Task {
            do {
                let type = try await model.addTab(
                    named: draft.cleanName,
                    singular: draft.cleanSingular,
                    icon: draft.icon,
                    color: draft.color
                )
                onAdded(type)
                dismiss()
            } catch {
                failure = describe(error)
            }
            isAdding = false
        }
    }
}

struct TabDraft: Equatable {
    var name = ""
    var singular = ""
    var icon = "doc.text"
    var color = TypeColor.blue

    var cleanName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var cleanSingular: String {
        let typed = singular.trimmingCharacters(in: .whitespacesAndNewlines)
        return typed.isEmpty ? cleanName : typed
    }

    var isComplete: Bool {
        !cleanName.isEmpty
    }
}

struct AddTabForm: View {
    @Binding var draft: TabDraft
    var nameIsFocused: FocusState<Bool>.Binding

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                SymbolGlyph(symbol: draft.icon, tint: TypePalette.tint(draft.color), size: 40)
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Name", text: $draft.name, prompt: Text("Name, for example Tasks"))
                        .textFieldStyle(.roundedBorder)
                        .focused(nameIsFocused)
                    TextField("One item", text: $draft.singular, prompt: Text("One item, for example Task"))
                        .textFieldStyle(.roundedBorder)
                }
            }
            Text("Icon")
                .font(.callout.weight(.medium))
                .foregroundStyle(.secondary)
            SymbolGrid(selected: draft.icon, tint: TypePalette.tint(draft.color)) { draft.icon = $0 }
            Text("Color")
                .font(.callout.weight(.medium))
                .foregroundStyle(.secondary)
            ColorSwatches(selected: draft.color) { draft.color = $0 }
        }
    }
}

struct AddFieldSheet: View {
    let type: ObjectType
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var label = ""
    @State private var kind = FieldKind.text
    @State private var choices: [String] = []
    @State private var failure: String?
    @State private var isAdding = false

    private var cleanLabel: String {
        label.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var cleanChoices: [String] {
        ChoiceList.cleaned(choices)
    }

    private var isComplete: Bool {
        !cleanLabel.isEmpty && (kind != .choice || !cleanChoices.isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add Field")
                .font(.headline)
            Form {
                TextField("Label", text: $label, prompt: Text("For example Due date"))
                Picker("Kind", selection: $kind) {
                    ForEach(FieldKindName.all, id: \.self) { kind in
                        Text(FieldKindName.title(kind)).tag(kind)
                    }
                }
            }
            .formStyle(.columns)
            if kind == .choice {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Choices")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.secondary)
                    ChoicesEditor(choices: $choices)
                        .frame(height: 150)
                }
            }
            if let failure {
                Text(failure)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("Add Field", action: add)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isComplete || isAdding)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private func add() {
        isAdding = true
        let label = cleanLabel
        let kind = kind
        let choices = cleanChoices
        Task {
            do {
                try await model.addField(to: type, label: label, kind: kind, choices: choices)
                dismiss()
            } catch {
                failure = describe(error)
            }
            isAdding = false
        }
    }
}

nonisolated enum ChoiceList {
    static func cleaned(_ choices: [String]) -> [String] {
        var seen: Set<String> = []
        return choices
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }
}

struct ChoicesEditor: View {
    @Binding var choices: [String]
    @State private var draft = ""

    var body: some View {
        VStack(spacing: 0) {
            List {
                ForEach(Array(choices.enumerated()), id: \.offset) { index, choice in
                    HStack(spacing: 6) {
                        TextField(
                            "Choice value",
                            text: Binding(
                                get: { choices.indices.contains(index) ? choices[index] : choice },
                                set: { value in
                                    if choices.indices.contains(index) {
                                        choices[index] = value
                                    }
                                }
                            )
                        )
                        .textFieldStyle(.plain)
                        .labelsHidden()
                        Button {
                            if choices.indices.contains(index) {
                                choices.remove(at: index)
                            }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(Text("Remove \(choice)"))
                    }
                }
                .onMove { source, destination in
                    choices.move(fromOffsets: source, toOffset: destination)
                }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: false))
            HStack(spacing: 6) {
                TextField("New choice", text: $draft, prompt: Text("New choice"))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addDraft)
                Button("Add", action: addDraft)
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.top, 6)
        }
    }

    private func addDraft() {
        let typed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else {
            return
        }
        if !choices.contains(where: { $0.caseInsensitiveCompare(typed) == .orderedSame }) {
            choices.append(typed)
        }
        draft = ""
    }
}

struct ChoicesSheet: View {
    let label: String
    let onSave: ([String]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var choices: [String]

    init(label: String, choices: [String], onSave: @escaping ([String]) -> Void) {
        self.label = label
        self.onSave = onSave
        _choices = State(initialValue: choices)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Choices for “\(label)”")
                .font(.headline)
            Text("The order here is the order of kanban columns. Notes that use a removed or renamed choice keep it in their files.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ChoicesEditor(choices: $choices)
                .frame(height: 200)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("Save") {
                    onSave(ChoiceList.cleaned(choices))
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(ChoiceList.cleaned(choices).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}
