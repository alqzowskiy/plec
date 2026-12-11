import PlecCore
import SwiftUI

struct DetailColumn: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let objectID = model.selectedObjectID, let client = model.client, model.selection != .trash {
            ObjectDetailView(objectID: objectID, client: client)
                .id(objectID)
        } else {
            placeholder
        }
    }

    @ViewBuilder
    private var placeholder: some View {
        switch model.selection {
        case .trash:
            EmptyStateView(
                symbol: "trash",
                title: String(localized: "Trash"),
                message: String(localized: "Deleted objects and boards stay here until you remove them for good.")
            )
        case .objects(let type) where model.count(for: type) == 0:
            Text("Nothing selected")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .objects(let type):
            EmptyStateView(
                symbol: model.typeCatalog.symbolName(of: type),
                title: String(localized: "Nothing selected"),
                message: String(localized: "Pick an item from the list, or press ⌘K to jump anywhere."),
                actionTitle: model.typeCatalog.newItemTitle(of: type),
                action: {
                    Task {
                        await model.createObject(of: type)
                    }
                }
            )
        default:
            EmptyStateView(
                symbol: "number",
                title: String(localized: "Nothing selected"),
                message: String(localized: "Pick an item from the list, or press ⌘K to jump anywhere."),
                actionTitle: String(localized: "New…"),
                action: {
                    model.isNewItemChooserPresented = true
                }
            )
        }
    }
}

struct ObjectDetailView: View {
    let objectID: String
    private let client: VaultClient
    @Environment(AppModel.self) private var model
    @State private var editor: ObjectEditorModel
    @FocusState private var titleIsFocused: Bool
    @State private var bodyFocusRequest = 0
    @State private var missingLinkTitle: String?
    @AppStorage("detail.linksVisible") private var linksAreVisible = false
    @Environment(\.listToggle) private var listToggle
    @State private var detailWidth: CGFloat = 0
    @AppStorage("detail.paperLinksVisible") private var paperLinksAreVisible = false
    @AppStorage("detail.pdfVisible") private var pdfIsVisible = true
    @AppStorage("detail.pdfFraction") private var pdfFraction = PaperSplitLayout.defaultFraction

    init(objectID: String, client: VaultClient) {
        self.objectID = objectID
        self.client = client
        _editor = State(initialValue: ObjectEditorModel(objectID: objectID, client: client))
    }

    private var isPaper: Bool {
        editor.detail?.objectType == .paper
    }

    private var showsPDF: Bool {
        isPaper && pdfIsVisible
    }

    private var showsLinks: Bool {
        isPaper ? paperLinksAreVisible : linksAreVisible
    }

    private var showsSidePanel: Bool {
        DetailLayout.showsSidePanel(isOn: showsLinks, width: detailWidth, showsPDF: showsPDF)
    }

    private func toggleLinks() {
        if isPaper {
            paperLinksAreVisible.toggle()
        } else {
            linksAreVisible.toggle()
        }
    }

    var body: some View {
        Group {
            if let detail = editor.detail {
                page(for: detail)
            } else if let failure = editor.loadFailure {
                EmptyStateView(
                    symbol: "exclamationmark.triangle",
                    title: String(localized: "This object cannot be opened"),
                    message: failure
                )
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .acceptsReaderQuotes(from: editor)
        .task {
            let sync = model.sync
            editor.onLocalEdit = {
                sync.noteEditing()
            }
            if let request = model.newObjectRequest(for: objectID) {
                editor.onCreated = { [weak model] id in
                    model?.newObjectWasSaved(id)
                }
                editor.onDiscarded = { [weak model] id in
                    model?.discardNewObject(id)
                }
                editor.begin(request)
                titleIsFocused = true
            } else {
                await editor.load()
            }
        }
        .onChange(of: model.objectsVersion) {
            Task {
                await editor.remoteMayHaveChanged()
            }
        }
        .onChange(of: model.titleFocusToken) {
            titleIsFocused = true
        }
        .onChange(of: titleIsFocused) { _, isFocused in
            if !isFocused {
                Task {
                    await editor.commitTitle()
                }
            }
        }
        .onDisappear {
            let editor = editor
            let model = model
            Task {
                model.report(await editor.saveBeforeLeaving())
            }
        }
        .confirmationDialog(
            missingLinkTitle.map { String(localized: "Create “\($0)”?") } ?? "",
            isPresented: Binding(
                get: { missingLinkTitle != nil },
                set: { isPresented in
                    if !isPresented {
                        missingLinkTitle = nil
                    }
                }
            ),
            titleVisibility: .visible,
            presenting: missingLinkTitle
        ) { title in
            ForEach(model.typeCatalog.creatableTypes, id: \.self) { type in
                Button(model.typeCatalog.singularTitle(of: type)) {
                    Task {
                        await model.createObject(of: type, title: title)
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { title in
            Text("Nothing in this space is called “\(title)” yet. Choose what it should be.")
        }
        .alert(
            "Something went wrong",
            isPresented: Binding(
                get: { editor.actionFailure != nil },
                set: { isPresented in
                    if !isPresented {
                        editor.actionFailure = nil
                    }
                }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(editor.actionFailure ?? "")
        }
    }

    private func page(for detail: ObjectDetail) -> some View {
        HStack(spacing: 0) {
            if showsPDF {
                PaperSplit(trailingFraction: $pdfFraction) {
                    note(for: detail, isCompact: true)
                } trailing: {
                    PaperPDFPane(editor: editor, client: client)
                }
                .transition(.opacity)
            } else {
                note(for: detail, isCompact: false)
            }
            if showsSidePanel {
                Rectangle()
                    .fill(Palette.line)
                    .frame(width: 1)
                ObjectInspector(editor: editor, detail: detail)
                    .frame(width: DetailLayout.sidePanelWidth)
                    .transition(.opacity)
            }
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            detailWidth = width
        }
        .animation(Motion.gentle, value: showsSidePanel)
        .animation(Motion.gentle, value: showsPDF)
    }

    private func note(for detail: ObjectDetail, isCompact: Bool) -> some View {
        @Bindable var editor = editor
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if editor.hasConflict {
                    ConflictBanner(editor: editor)
                        .padding(.bottom, 18)
                }
                HStack(spacing: 8) {
                    if let listToggle {
                        Button {
                            listToggle.toggle()
                        } label: {
                            Image(systemName: "sidebar.left")
                                .font(.system(size: 13, weight: .medium))
                                .frame(width: 28, height: 26)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(listToggle.isListVisible ? Palette.textPrimary : Palette.textTertiary)
                        .help(listToggle.isListVisible ? String(localized: "Hide List") : String(localized: "Show List"))
                        .accessibilityLabel(
                            listToggle.isListVisible ? String(localized: "Hide List") : String(localized: "Show List")
                        )
                        .padding(.leading, -6)
                    }
                    TypeGlyph(type: detail.objectType, size: 20)
                    Text(model.typeCatalog.singularTitle(of: detail.objectType))
                        .font(.callout.weight(.medium))
                        .foregroundStyle(model.typeCatalog.tint(of: detail.objectType))
                    if let staleness = model.projectMemory.staleness(of: objectID),
                        ProjectMemoryDisplay.showsBadge(staleness)
                    {
                        StaleBadge(staleness: staleness)
                    }
                    Spacer(minLength: 0)
                    ViewersLine(viewers: model.sync.viewers(of: objectID))
                    actions(for: detail)
                }
                .padding(.bottom, 10)
                TextField(
                    "Title",
                    text: $editor.title,
                    prompt: Text(model.typeCatalog.appearance(of: detail.objectType).namePrompt)
                        .foregroundStyle(Palette.textTertiary),
                    axis: .vertical
                )
                .textFieldStyle(.plain)
                .font(.system(size: 26, weight: .bold))
                .focused($titleIsFocused)
                .onSubmit {
                    titleIsFocused = false
                    bodyFocusRequest += 1
                }
                    .padding(.bottom, 16)
                PropertyListView(editor: editor)
                    .padding(.bottom, 24)
                MarkdownEditor(
                    text: $editor.bodyText,
                    linkSuggestions: { [model] query in
                        await model.linkSuggestions(for: query)
                    },
                    onOpenLink: { target in
                        Task {
                            await editor.flush()
                            if case .missing(let title) = await model.openLink(target: target) {
                                missingLinkTitle = title
                            }
                        }
                    },
                    imageBaseURL: model.vaultPath.isEmpty ? nil : URL(filePath: model.vaultPath, directoryHint: .isDirectory),
                    onImportImage: { [model] item in
                        try? await model.client?.perform { try $0.saveAttachment(suggestedName: item.suggestedFileName, bytes: item.data) }
                    },
                    focusRequest: bodyFocusRequest,
                    placeholder: model.typeCatalog.appearance(of: detail.objectType).bodyGuidance,
                    onLinkRelation: { targetID, type in
                        Task {
                            await editor.addRelation(to: targetID, type: type)
                        }
                    }
                )
                .frame(minHeight: 160, alignment: .top)
                if !editor.isNew {
                    SourcesSection(objectID: objectID) {
                        await editor.flush()
                    }
                    ConnectionsSection(editor: editor, detail: detail) { title, type in
                        Task {
                            await editor.flush()
                            await model.createObject(of: type, title: title)
                        }
                    }
                    .padding(.top, 36)
                }
            }
            .padding(.horizontal, isCompact ? Metrics.compactPagePadding : Metrics.pagePadding)
            .padding(.vertical, 28)
            .frame(maxWidth: Metrics.pageWidth + Metrics.pagePadding * 2, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    private func actions(for detail: ObjectDetail) -> some View {
        HStack(spacing: 4) {
            if detail.objectType == .paper {
                Button {
                    pdfIsVisible.toggle()
                } label: {
                    Image(systemName: "doc.richtext")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 28, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(pdfIsVisible ? Palette.textPrimary : Palette.textTertiary)
                .help(pdfIsVisible ? ReaderStrings.Pane.hidePDF : ReaderStrings.Pane.showPDF)
                .accessibilityLabel(pdfIsVisible ? ReaderStrings.Pane.hidePDF : ReaderStrings.Pane.showPDF)
            }
            Button {
                toggleLinks()
            } label: {
                Image(systemName: "sidebar.trailing")
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 28, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(showsLinks ? Palette.textPrimary : Palette.textTertiary)
            .help(showsLinks ? String(localized: "Hide Local Graph") : String(localized: "Show Local Graph"))
            .accessibilityLabel(showsLinks ? String(localized: "Hide Local Graph") : String(localized: "Show Local Graph"))
            Menu {
                Button("Show in Finder") {
                    let path = model.client?.workspace.absolutePath(relative: detail.path) ?? ""
                    NSWorkspace.shared.selectFile(path, inFileViewerRootedAtPath: "")
                }
                Button("Copy Link") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("[[\(detail.title)]]", forType: .string)
                }
                if detail.objectType == .paper {
                    Button("Copy Citation") {
                        Task {
                            await SpaceExporter.copyCitation(of: detail.id, model: model)
                        }
                    }
                    Button("Copy BibTeX") {
                        Task {
                            await SpaceExporter.copyBibtex(of: detail.id, model: model)
                        }
                    }
                }
                Divider()
                Button("Move to Trash", role: .destructive) {
                    Task {
                        await model.trashObject(id: detail.id)
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 28, height: 26)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .foregroundStyle(Palette.textSecondary)
            .fixedSize()
            .accessibilityLabel("More")
        }
    }
}

struct ConflictBanner: View {
    let editor: ObjectEditorModel

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("This object was changed elsewhere")
                    .font(.callout.weight(.semibold))
                Text("Another program saved a different version while you were editing.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Use Their Version") {
                Task {
                    await editor.useOtherVersion()
                }
            }
            Button("Keep Mine") {
                Task {
                    await editor.keepMyVersion()
                }
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(12)
        .background(
            Color.orange.opacity(0.1),
            in: RoundedRectangle(cornerRadius: Metrics.cornerMedium, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Metrics.cornerMedium, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.25), lineWidth: 1)
        )
    }
}
