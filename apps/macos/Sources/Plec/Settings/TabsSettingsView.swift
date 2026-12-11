import PlecCore
import SwiftUI

nonisolated enum FieldKindName {
    static let all: [FieldKind] = [.text, .longText, .integer, .number, .list, .choice, .date, .checkbox, .url]

    static func title(_ kind: FieldKind) -> String {
        switch kind {
        case .text: String(localized: "Text")
        case .longText: String(localized: "Long text")
        case .integer: String(localized: "Whole number")
        case .number: String(localized: "Number")
        case .list: String(localized: "List")
        case .choice: String(localized: "Choice")
        case .date: String(localized: "Date")
        case .checkbox: String(localized: "Checkbox")
        case .url: String(localized: "Link")
        }
    }
}

nonisolated enum TabViewName {
    static func title(_ view: TypeView) -> String {
        switch view {
        case .list: String(localized: "List")
        case .table: String(localized: "Table")
        case .kanban: String(localized: "Kanban")
        }
    }
}

struct TabsSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: ObjectType?
    @State private var isAddingTab = false
    @State private var removal: TabRemoval?
    @State private var failure: String?

    static let paneHeight: CGFloat = 560

    private var catalog: TypeCatalog {
        model.typeCatalog
    }

    private var selectedType: ObjectType? {
        if let selection, catalog.contains(selection) {
            return selection
        }
        return catalog.allTypes.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !model.spaceProblems.isEmpty {
                SpaceProblemNotice(problems: model.spaceProblems) {
                    Task {
                        await model.reloadSpace()
                    }
                }
            }
            HStack(alignment: .top, spacing: 14) {
                tabList
                    .frame(width: 184)
                Group {
                    if let type = selectedType, let definition = catalog.definition(of: type) {
                        TabDetailView(definition: definition, failure: $failure)
                            .id(type)
                    } else {
                        Text("Open a space to change its tabs.")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .disabled(!model.canEditSpace)
            }
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 8)
        .frame(height: Self.paneHeight)
        .onChange(of: catalog.allTypes, initial: true) { _, types in
            if selection.map({ !types.contains($0) }) ?? true {
                selection = types.first
            }
        }
        .sheet(isPresented: $isAddingTab) {
            AddTabSheet { type in
                selection = type
            }
        }
        .alert(
            removal?.title ?? "",
            isPresented: Binding(
                get: { removal != nil },
                set: { isPresented in
                    if !isPresented {
                        removal = nil
                    }
                }
            ),
            presenting: removal
        ) { removal in
            if removal.canRemove {
                Button("Remove", role: .destructive) {
                    remove(removal.type)
                }
                Button("Cancel", role: .cancel) {}
            } else {
                Button("OK", role: .cancel) {}
            }
        } message: { removal in
            Text(removal.message)
        }
    }

    private var tabList: some View {
        VStack(spacing: 0) {
            List(selection: $selection) {
                ForEach(catalog.allTypes, id: \.self) { type in
                    TabListRow(appearance: catalog.appearance(of: type), count: model.count(for: type))
                        .tag(type)
                        .contextMenu {
                            let isHidden = catalog.appearance(of: type).isHidden
                            Button(isHidden ? String(localized: "Show in Sidebar") : String(localized: "Hide from Sidebar")) {
                                run { try await model.setTab(type, hidden: !isHidden) }
                            }
                            .disabled(!model.canEditSpace)
                        }
                        .moveDisabled(!model.canEditSpace)
                }
                .onMove(perform: move)
            }
            .listStyle(.bordered(alternatesRowBackgrounds: false))
            .accessibilityLabel(Text("Tabs"))
            HStack(spacing: 0) {
                Button {
                    isAddingTab = true
                } label: {
                    Image(systemName: "plus")
                        .frame(width: 24, height: 22)
                        .contentShape(Rectangle())
                }
                .help("Add Tab…")
                .accessibilityLabel("Add Tab…")
                Divider()
                    .frame(height: 14)
                Button {
                    if let type = selectedType {
                        removal = TabRemoval(appearance: catalog.appearance(of: type), count: model.count(for: type))
                    }
                } label: {
                    Image(systemName: "minus")
                        .frame(width: 24, height: 22)
                        .contentShape(Rectangle())
                }
                .help("Remove Tab…")
                .accessibilityLabel("Remove Tab…")
                .disabled(selectedType.map { catalog.appearance(of: $0).builtin != nil } ?? true)
                Spacer(minLength: 0)
            }
            .buttonStyle(.borderless)
            .padding(.top, 4)
            .disabled(!model.canEditSpace)
            Text("Drag to change the order.")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 2)
        }
    }

    private func move(_ source: IndexSet, _ destination: Int) {
        run { try await model.moveTabs(fromOffsets: source, toOffset: destination) }
    }

    private func remove(_ type: ObjectType) {
        run {
            try await model.removeTab(type)
            selection = nil
        }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        failure = nil
        Task {
            do {
                try await work()
            } catch {
                failure = describe(error)
            }
        }
    }
}

struct TabRemoval: Equatable {
    let type: ObjectType
    let name: String
    let count: UInt64

    init(appearance: TypeAppearance, count: UInt64) {
        type = appearance.type
        name = appearance.pluralTitle
        self.count = count
    }

    var canRemove: Bool {
        count == 0
    }

    var title: String {
        canRemove ? String(localized: "Remove the tab “\(name)”?") : String(localized: "“\(name)” still has notes")
    }

    var message: String {
        if canRemove {
            return String(localized: "The tab leaves the sidebar and space.yaml. Its folder stays where it is.")
        }
        return String(localized: "A tab can be removed only when it is empty. Move its \(Int(count)) notes to the Trash first, or hide the tab instead.")
    }
}

struct TabListRow: View {
    let appearance: TypeAppearance
    let count: UInt64

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: appearance.symbolName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(appearance.tint)
                .frame(width: 18)
            Text(appearance.pluralTitle)
                .lineLimit(1)
                .foregroundStyle(appearance.isHidden ? Palette.textTertiary : Palette.textPrimary)
            Spacer(minLength: 4)
            if appearance.isHidden {
                Image(systemName: "eye.slash")
                    .font(.system(size: 10))
                    .foregroundStyle(Palette.textTertiary)
                    .help("Hidden from the sidebar")
                    .accessibilityLabel("Hidden from the sidebar")
            }
            if count > 0 {
                Text(verbatim: String(count))
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(Palette.textTertiary)
            }
        }
        .padding(.vertical, 2)
    }
}

struct TabDetailView: View {
    let definition: TypeDefinition
    @Binding var failure: String?
    @Environment(AppModel.self) private var model
    @State private var name = ""
    @State private var singular = ""
    @State private var isAddingField = false
    @State private var renaming: FieldDefinition?
    @State private var label = ""
    @State private var editingChoices: FieldDefinition?
    @State private var removingField: FieldDefinition?
    @FocusState private var focusedName: NameField?

    private enum NameField {
        case plural
        case singular
    }

    private var type: ObjectType {
        definition.id
    }

    private var appearance: TypeAppearance {
        TypeAppearance(definition: definition)
    }

    private var isBuiltin: Bool {
        definition.builtin != nil
    }

    private var choiceFields: [FieldDefinition] {
        definition.fields.filter { $0.kind == .choice }
    }

    private var views: [TypeView] {
        choiceFields.isEmpty ? [.list, .table] : [.list, .table, .kanban]
    }

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $name, prompt: Text(definition.builtin.map(TypeAppearance.builtinPluralTitle) ?? ""))
                    .focused($focusedName, equals: .plural)
                    .onSubmit(commitNames)
                TextField("One item", text: $singular, prompt: Text(definition.builtin.map(TypeAppearance.builtinSingularTitle) ?? ""))
                    .focused($focusedName, equals: .singular)
                    .onSubmit(commitNames)
                Toggle(
                    "Show in sidebar",
                    isOn: Binding(
                        get: { !definition.hidden },
                        set: { shown in run { try await model.setTab(type, hidden: !shown) } }
                    )
                )
            } footer: {
                if isBuiltin {
                    Text("A built-in tab. Leave the names empty to use the standard ones.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Section("Icon") {
                SymbolGrid(selected: appearance.symbolName, tint: appearance.tint) { symbol in
                    run { try await model.updateTab(type, TypePatch(icon: symbol)) }
                }
            }
            Section("Color") {
                ColorSwatches(selected: definition.color) { color in
                    run { try await model.updateTab(type, TypePatch(color: color)) }
                }
            }
            Section {
                Picker(
                    "Opens as",
                    selection: Binding(
                        get: { views.contains(definition.view) ? definition.view : .list },
                        set: { view in run { try await model.setDefaultView(view, for: type) } }
                    )
                ) {
                    ForEach(views, id: \.self) { view in
                        Text(TabViewName.title(view)).tag(view)
                    }
                }
                if !choiceFields.isEmpty {
                    Picker(
                        "Kanban columns",
                        selection: Binding(
                            get: { definition.kanbanField ?? choiceFields.first?.name ?? "" },
                            set: { name in run { try await model.setKanbanGrouping(name, for: type) } }
                        )
                    ) {
                        ForEach(choiceFields, id: \.name) { field in
                            Text(fieldLabel(field)).tag(field.name)
                        }
                    }
                }
            } header: {
                Text("View")
            } footer: {
                if choiceFields.isEmpty {
                    Text("Kanban needs a choice field to make its columns.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                ForEach(definition.fields, id: \.name) { field in
                    FieldDefinitionRow(
                        label: fieldLabel(field),
                        kind: FieldKindName.title(field.kind),
                        choices: field.kind == .choice ? field.choices.map { field.builtin ? DisplayText.choice($0) : $0 } : [],
                        isFixed: field.builtin,
                        onRename: {
                            label = fieldLabel(field)
                            renaming = field
                        },
                        onEditChoices: field.kind == .choice ? { editingChoices = field } : nil,
                        onRemove: { removingField = field }
                    )
                }
                Button("Add Field…") {
                    isAddingField = true
                }
            } header: {
                Text("Fields")
            } footer: {
                Text("Built-in fields are fixed. Removing a field keeps its values in the files.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: adoptNames)
        .onChange(of: definition) {
            if focusedName == nil {
                adoptNames()
            }
        }
        .onChange(of: focusedName) { previous, current in
            if previous != nil, current == nil {
                commitNames()
            }
        }
        .onDisappear(perform: commitNames)
        .sheet(isPresented: $isAddingField) {
            AddFieldSheet(type: type)
        }
        .sheet(item: $editingChoices) { field in
            ChoicesSheet(label: fieldLabel(field), choices: field.choices) { choices in
                run { try await model.setChoices(choices, ofField: field.name, in: type) }
            }
        }
        .alert(
            "Rename Field",
            isPresented: Binding(
                get: { renaming != nil },
                set: { isPresented in
                    if !isPresented {
                        renaming = nil
                    }
                }
            )
        ) {
            TextField("Label", text: $label)
            Button("Rename") {
                if let field = renaming {
                    let newLabel = label
                    run { try await model.relabelField(field.name, of: type, to: newLabel) }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert(
            removingField.map { String(localized: "Remove the field “\(fieldLabel($0))”?") } ?? "",
            isPresented: Binding(
                get: { removingField != nil },
                set: { isPresented in
                    if !isPresented {
                        removingField = nil
                    }
                }
            ),
            presenting: removingField
        ) { field in
            Button("Remove", role: .destructive) {
                run { try await model.removeField(field.name, from: type) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The field leaves this tab. Values already written stay in the files, so nothing is lost and adding the field again brings them back.")
        }
    }

    private func fieldLabel(_ field: FieldDefinition) -> String {
        field.builtin ? DisplayText.fieldName(field.name) : field.displayLabel
    }

    private func adoptNames() {
        name = definition.name ?? (isBuiltin ? "" : appearance.pluralTitle)
        singular = definition.singular ?? (isBuiltin ? "" : appearance.singularTitle)
    }

    private func commitNames() {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSingular = singular.trimmingCharacters(in: .whitespacesAndNewlines)
        let currentName = definition.name ?? ""
        let currentSingular = definition.singular ?? ""
        guard cleanName != currentName || cleanSingular != currentSingular else {
            return
        }
        guard isBuiltin || !cleanName.isEmpty else {
            name = currentName
            failure = String(localized: "A tab needs a name.")
            return
        }
        let patch = TypePatch(
            name: cleanName != currentName ? cleanName : nil,
            singular: cleanSingular != currentSingular ? (cleanSingular.isEmpty && !isBuiltin ? cleanName : cleanSingular) : nil
        )
        run { try await model.updateTab(type, patch) }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        failure = nil
        Task {
            do {
                try await work()
            } catch {
                failure = describe(error)
            }
        }
    }
}

extension FieldDefinition: @retroactive Identifiable {
    public var id: String {
        name
    }
}

struct FieldDefinitionRow: View {
    let label: String
    let kind: String
    let choices: [String]
    let isFixed: Bool
    let onRename: () -> Void
    let onEditChoices: (() -> Void)?
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .lineLimit(1)
                Text(choices.isEmpty ? kind : "\(kind): \(choices.joined(separator: ", "))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 4)
            if isFixed {
                Text("Built-in")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .help("Built-in fields cannot be changed or removed.")
            } else {
                Menu {
                    Button("Rename…", action: onRename)
                    if let onEditChoices {
                        Button("Edit Choices…", action: onEditChoices)
                    }
                    Divider()
                    Button("Remove…", role: .destructive, action: onRemove)
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(width: 20, height: 18)
                        .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.borderless)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel(Text("Edit \(label)"))
            }
        }
    }
}
