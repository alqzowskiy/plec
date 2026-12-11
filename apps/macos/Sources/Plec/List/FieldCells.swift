import PlecCore
import SwiftUI

struct TableCellAddress: Hashable {
    let row: String
    let column: String
}

struct FieldCell: View {
    let field: TypeField
    let value: FieldValue?
    let isEditing: Bool
    let suggestions: [String]
    let onBeginEditing: () -> Void
    let onEndEditing: () -> Void
    let onCommit: (FieldValue?) -> Void

    var body: some View {
        switch field.traits.editor {
        case .text, .integer, .number, .date:
            TextValueCell(
                field: field,
                value: value,
                isEditing: isEditing,
                onBeginEditing: onBeginEditing,
                onEndEditing: onEndEditing,
                onCommit: onCommit
            )
        case .choice:
            ChoiceValueCell(field: field, value: value, onCommit: onCommit)
        case .list:
            ListValueCell(
                label: field.label,
                values: FieldDisplay.list(of: value),
                prefix: "",
                placeholder: String(localized: "Add"),
                suggestions: suggestions,
                isEditing: isEditing,
                onBeginEditing: onBeginEditing,
                onEndEditing: onEndEditing,
                onFinish: { values in
                    switch FieldInput.list(values) {
                    case .set(let list): onCommit(list)
                    case .clear: onCommit(nil)
                    case .invalid: break
                    }
                }
            )
        case .checkbox:
            CheckboxValueCell(field: field, value: value, onCommit: onCommit)
        case .readOnly:
            CellText(text: FieldDisplay.text(of: value, in: field))
        }
    }
}

struct CheckboxValueCell: View {
    let field: TypeField
    let value: FieldValue?
    let onCommit: (FieldValue?) -> Void

    private var isOn: Bool {
        if case .bool(let isOn) = value {
            return isOn
        }
        return false
    }

    var body: some View {
        Toggle(
            field.label,
            isOn: Binding(
                get: { isOn },
                set: { onCommit(.bool(value: $0)) }
            )
        )
        .toggleStyle(.checkbox)
        .labelsHidden()
        .padding(.horizontal, TableLayout.cellPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

struct CellText: View {
    let text: String
    var style: Color = Palette.textSecondary

    var body: some View {
        Text(text)
            .font(.system(size: 12.5))
            .monospacedDigit()
            .foregroundStyle(style)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, TableLayout.cellPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .help(text)
    }
}

struct TextValueCell: View {
    let field: TypeField
    let value: FieldValue?
    let isEditing: Bool
    let onBeginEditing: () -> Void
    let onEndEditing: () -> Void
    let onCommit: (FieldValue?) -> Void

    private var shown: String {
        FieldDisplay.text(of: value, in: field)
    }

    var body: some View {
        if isEditing {
            InlineTextEditor(label: field.label, initial: shown) { typed in
                onEndEditing()
                guard let typed else {
                    return
                }
                switch FieldInput.parse(typed, for: field) {
                case .set(let parsed): onCommit(parsed)
                case .clear: onCommit(nil)
                case .invalid: NSSound.beep()
                }
            }
        } else {
            CellText(text: shown)
                .onTapGesture(count: 2, perform: onBeginEditing)
        }
    }
}

struct InlineTextEditor: View {
    let label: String
    let onFinish: (String?) -> Void
    @State private var draft: String
    @State private var isFinished = false
    @FocusState private var isFocused: Bool

    init(label: String, initial: String, onFinish: @escaping (String?) -> Void) {
        self.label = label
        self.onFinish = onFinish
        _draft = State(initialValue: initial)
    }

    var body: some View {
        TextField(label, text: $draft, prompt: Text(verbatim: ""))
            .textFieldStyle(.plain)
            .labelsHidden()
            .font(.system(size: 12.5))
            .monospacedDigit()
            .focused($isFocused)
            .padding(.horizontal, TableLayout.cellPadding - 2)
            .frame(maxHeight: .infinity)
            .background(Palette.raised, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.75), lineWidth: 1)
            )
            .padding(.vertical, 3)
            .padding(.horizontal, 2)
            .task {
                isFocused = true
            }
            .onSubmit {
                finish(draft)
            }
            .onExitCommand {
                finish(nil)
            }
            .onChange(of: isFocused) { _, focused in
                if !focused {
                    finish(draft)
                }
            }
    }

    private func finish(_ value: String?) {
        guard !isFinished else {
            return
        }
        isFinished = true
        onFinish(value)
    }
}

struct ChoiceValueCell: View {
    let field: TypeField
    let value: FieldValue?
    let onCommit: (FieldValue?) -> Void

    private var selected: String? {
        FieldDisplay.choice(of: value, in: field)
    }

    var body: some View {
        Menu {
            Picker(
                field.label,
                selection: Binding(
                    get: { selected },
                    set: { choice in
                        onCommit(choice.map { .text(value: $0) })
                    }
                )
            ) {
                if field.defaultChoice == nil {
                    Text("No value").tag(String?.none)
                }
                ForEach(field.choices, id: \.self) { choice in
                    Text(field.label(forChoice: choice)).tag(String?.some(choice))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 5) {
                if let selected {
                    ChoiceGlyph(fieldName: field.name, value: selected)
                    Text(field.label(forChoice: selected))
                        .foregroundStyle(Palette.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .font(.system(size: 12.5))
            .padding(.horizontal, TableLayout.cellPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel(field.label)
        .accessibilityValue(selected.map(field.label(forChoice:)) ?? "")
    }
}

struct ListValueCell: View {
    let label: String
    let values: [String]
    let prefix: String
    let placeholder: String
    let suggestions: [String]
    let isEditing: Bool
    let onBeginEditing: () -> Void
    let onEndEditing: () -> Void
    let onFinish: ([String]) -> Void

    var body: some View {
        CellText(text: values.map { prefix + $0 }.joined(separator: ", "))
            .onTapGesture(count: 2, perform: onBeginEditing)
            .popover(
                isPresented: Binding(
                    get: { isEditing },
                    set: { isPresented in
                        if !isPresented {
                            onEndEditing()
                        }
                    }
                ),
                arrowEdge: .bottom
            ) {
                ListValueEditor(
                    values: values,
                    placeholder: placeholder,
                    prefix: prefix,
                    suggestions: suggestions,
                    onFinish: onFinish
                )
            }
            .accessibilityLabel(label)
    }
}

struct ListValueEditor: View {
    let placeholder: String
    let prefix: String
    let suggestions: [String]
    let onFinish: ([String]) -> Void
    @State private var draft: [String]

    init(
        values: [String],
        placeholder: String,
        prefix: String,
        suggestions: [String],
        onFinish: @escaping ([String]) -> Void
    ) {
        self.placeholder = placeholder
        self.prefix = prefix
        self.suggestions = suggestions
        self.onFinish = onFinish
        _draft = State(initialValue: values)
    }

    var body: some View {
        TokenField(
            values: draft,
            placeholder: placeholder,
            prefix: prefix,
            suggestions: suggestions,
            onChange: { draft = $0 }
        )
        .font(.callout)
        .padding(12)
        .frame(width: 300, alignment: .topLeading)
        .onDisappear {
            onFinish(draft)
        }
    }
}
