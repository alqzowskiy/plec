import AppKit
import PDFKit
import SwiftUI

struct ReaderView: View {
    @State private var reader: ReaderModel

    init(reader: ReaderModel) {
        _reader = State(initialValue: reader)
    }

    var body: some View {
        ZStack {
            content
        }
        .navigationTitle(reader.title.isEmpty ? ReaderStrings.Entry.windowTitle : reader.title)
        .task {
            if reader.phase == .loading {
                await reader.load()
            }
        }
        .onDisappear {
            reader.stop()
        }
        .alert(
            reader.failure?.title ?? "",
            isPresented: Binding(
                get: { reader.failure != nil },
                set: { isPresented in
                    if !isPresented {
                        reader.failure = nil
                    }
                }
            ),
            presenting: reader.failure
        ) { _ in
            Button(ReaderStrings.Failures.ok, role: .cancel) {}
        } message: { failure in
            Text(failure.message)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch reader.phase {
        case .loading:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .ready:
            ReaderSplitView(reader: reader)
        case .locked:
            ReaderPasswordView(reader: reader)
        case .noFile:
            EmptyStateView(
                symbol: "doc",
                title: ReaderStrings.States.noFileTitle,
                message: ReaderStrings.States.noFileMessage
            )
        case .missing(let path):
            EmptyStateView(
                symbol: "doc.questionmark",
                title: ReaderStrings.States.missingTitle,
                message: ReaderStrings.States.missingMessage(path),
                actionTitle: ReaderStrings.States.showInFinder,
                action: revealFolder
            )
        case .notPDF(let name):
            EmptyStateView(
                symbol: "exclamationmark.triangle",
                title: ReaderStrings.States.notPDFTitle,
                message: ReaderStrings.States.notPDFMessage(name),
                actionTitle: ReaderStrings.States.showInFinder,
                action: revealFile
            )
        case .unavailable:
            EmptyStateView(
                symbol: "doc.text.magnifyingglass",
                title: ReaderStrings.States.unavailableTitle,
                message: ReaderStrings.States.unavailableMessage
            )
        }
    }

    private func revealFile() {
        if let url = reader.fileURL {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    private func revealFolder() {
        guard let url = reader.fileURL else {
            return
        }
        var folder = url.deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)), folder.pathComponents.count > 1 {
            folder = folder.deletingLastPathComponent()
        }
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }
}

struct ReaderSplitView: View {
    @Bindable var reader: ReaderModel

    var body: some View {
        NavigationSplitView(
            columnVisibility: Binding(
                get: { reader.isSidebarVisible ? .all : .detailOnly },
                set: { reader.isSidebarVisible = $0 != .detailOnly }
            )
        ) {
            ReaderSidebar(reader: reader)
                .navigationSplitViewColumnWidth(min: 190, ideal: 236, max: 340)
        } detail: {
            ReaderDocumentPane(reader: reader)
        }
        .toolbar {
            ReaderToolbar(reader: reader)
        }
    }
}

struct ReaderDocumentPane: View {
    @Bindable var reader: ReaderModel

    var body: some View {
        VStack(spacing: 0) {
            if reader.isFindVisible {
                ReaderFindBar(reader: reader)
                    .transition(.move(edge: .top).combined(with: .opacity))
                Divider()
            }
            if let banner = reader.banner {
                ReaderBanner(text: banner)
                Divider()
            }
            ReaderPDFRepresentable(pdfView: reader.pdfView)
        }
        .overlay(alignment: .bottom) {
            if let notice = reader.notice {
                ReaderNoticeView(notice: notice)
                    .padding(.bottom, 22)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .id(notice.id)
            }
        }
        .animation(Motion.gentle, value: reader.notice)
        .animation(Motion.quick, value: reader.isFindVisible)
    }
}

struct ReaderToolbar: ToolbarContent {
    @Bindable var reader: ReaderModel

    @ToolbarContentBuilder
    private var pageField: some ToolbarContent {
        if #available(macOS 26.0, *) {
            ToolbarItem {
                ReaderPageField(reader: reader)
            }
            .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem {
                ReaderPageField(reader: reader)
            }
        }
    }

    @ToolbarContentBuilder
    private var gap: some ToolbarContent {
        if #available(macOS 26.0, *) {
            ToolbarSpacer(.fixed)
        }
    }

    var body: some ToolbarContent {
        pageField
        gap
        ToolbarItem {
            ControlGroup {
                Button(ReaderStrings.Toolbar.zoomOut, systemImage: "minus.magnifyingglass") {
                    reader.zoomOut()
                }
                .help(ReaderStrings.Toolbar.zoomOut)
                Button(ReaderStrings.Toolbar.zoomIn, systemImage: "plus.magnifyingglass") {
                    reader.zoomIn()
                }
                .help(ReaderStrings.Toolbar.zoomIn)
                Toggle(
                    ReaderStrings.Toolbar.fitWidth,
                    systemImage: "arrow.left.and.right",
                    isOn: Binding(
                        get: { reader.isFitWidth },
                        set: { fits in
                            if fits {
                                reader.fitWidth()
                            } else {
                                reader.actualSize()
                            }
                        }
                    )
                )
                .help(ReaderStrings.Toolbar.fitWidth)
            } label: {
                Label(ReaderStrings.Toolbar.zoom, systemImage: "plus.magnifyingglass")
            }
        }
        gap
        ToolbarItem {
            ControlGroup {
                highlightMenu
                Button(ReaderStrings.Toolbar.addToNote, systemImage: "text.quote") {
                    Task {
                        await reader.addSelectionToNote()
                    }
                }
                .help(ReaderStrings.Toolbar.addToNoteHelp)
                .disabled(!reader.canQuoteSelection)
            } label: {
                Label(ReaderStrings.Toolbar.highlight, systemImage: "highlighter")
            }
        }
        gap
        ToolbarItem {
            Button(ReaderStrings.Toolbar.find, systemImage: "magnifyingglass") {
                if reader.isFindVisible {
                    reader.closeFind()
                } else {
                    reader.showFind()
                }
            }
            .help(ReaderStrings.Toolbar.findHelp)
        }
    }

    private var highlightMenu: some View {
        Menu {
            Picker(
                ReaderStrings.Menu.highlightColor,
                selection: Binding(
                    get: { reader.highlightColor },
                    set: { reader.chooseHighlightColor($0) }
                )
            ) {
                ForEach(HighlightColor.allCases) { color in
                    Label {
                        Text(color.title)
                    } icon: {
                        Image(nsImage: color.swatch)
                    }
                    .tag(color)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Label(ReaderStrings.Toolbar.highlight, systemImage: "highlighter")
        } primaryAction: {
            reader.highlightSelection()
        }
        .help(ReaderStrings.Toolbar.highlightHelp)
        .disabled(!reader.canHighlightSelection)
    }
}

struct ReaderPageField: View {
    let reader: ReaderModel
    @State private var text = ""
    @FocusState private var isFocused: Bool

    private var currentText: String {
        String(reader.pageIndex + 1)
    }

    private var fieldWidth: CGFloat {
        CGFloat(max(String(reader.pageCount).count, 1)) * 8 + 8
    }

    var body: some View {
        HStack(spacing: 4) {
            TextField(ReaderStrings.Toolbar.page, text: $text)
                .textFieldStyle(.plain)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: fieldWidth)
                .focused($isFocused)
                .onSubmit(commit)
            Text(ReaderStrings.Toolbar.pageCount(reader.pageCount))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .fixedSize()
        }
        .padding(.horizontal, 6)
        .help(ReaderStrings.Toolbar.goToPage)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(ReaderStrings.Toolbar.pagePosition(reader.pageIndex + 1, of: reader.pageCount))
        .onAppear {
            text = currentText
        }
        .onChange(of: reader.pageIndex) {
            if !isFocused {
                text = currentText
            }
        }
        .onChange(of: reader.pageFieldFocusToken) {
            isFocused = true
        }
        .onChange(of: isFocused) { _, focused in
            if !focused {
                text = currentText
            }
        }
    }

    private func commit() {
        if let number = Int(text.trimmingCharacters(in: .whitespaces)) {
            reader.go(toPageNumber: number)
        }
        text = currentText
    }
}

struct ReaderFindBar: View {
    @Bindable var reader: ReaderModel
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .imageScale(.small)
                    .foregroundStyle(.secondary)
                TextField(ReaderStrings.Find.placeholder, text: $reader.findQuery)
                    .textFieldStyle(.plain)
                    .focused($isFocused)
                    .onSubmit {
                        reader.nextMatch()
                    }
                    .onExitCommand {
                        reader.closeFind()
                    }
                if !reader.findStatus.isEmpty {
                    Text(reader.findStatus)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                Color.primary.opacity(0.06),
                in: RoundedRectangle(cornerRadius: Metrics.cornerSmall + 1, style: .continuous)
            )
            .frame(maxWidth: 380)
            ControlGroup {
                Button(ReaderStrings.Find.previous, systemImage: "chevron.up") {
                    reader.previousMatch()
                }
                .help(ReaderStrings.Find.previous)
                Button(ReaderStrings.Find.next, systemImage: "chevron.down") {
                    reader.nextMatch()
                }
                .help(ReaderStrings.Find.next)
            }
            .labelStyle(.iconOnly)
            .fixedSize()
            .disabled(reader.matches.isEmpty)
            Spacer(minLength: 0)
            Button(ReaderStrings.Find.done) {
                reader.closeFind()
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
        .onAppear {
            isFocused = true
        }
        .onChange(of: reader.findFocusToken) {
            isFocused = true
        }
    }
}

struct ReaderBanner: View {
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "info.circle")
                .foregroundStyle(.secondary)
            Text(text)
                .foregroundStyle(.secondary)
                .lineLimit(3)
            Spacer(minLength: 0)
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(.bar)
    }
}

struct ReaderNoticeView: View {
    let notice: ReaderNotice

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: notice.symbol)
                .font(.callout.weight(.semibold))
                .foregroundStyle(.tint)
            Text(notice.text)
                .font(.callout)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
        .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
        .accessibilityElement(children: .combine)
    }
}

struct ReaderPasswordView: View {
    let reader: ReaderModel
    @State private var password = ""

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.doc")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.tertiary)
            VStack(spacing: 5) {
                Text(ReaderStrings.States.lockedTitle)
                    .font(.title3.weight(.semibold))
                Text(ReaderStrings.States.lockedMessage)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 340)
            }
            HStack(spacing: 8) {
                SecureField(ReaderStrings.States.password, text: $password)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
                    .onSubmit(unlock)
                Button(ReaderStrings.States.unlock, action: unlock)
                    .keyboardShortcut(.defaultAction)
                    .disabled(password.isEmpty)
            }
            .controlSize(.large)
            .padding(.top, 4)
            Text(ReaderStrings.States.wrongPassword)
                .font(.callout)
                .foregroundStyle(.red)
                .opacity(reader.passwordFailed ? 1 : 0)
                .accessibilityHidden(!reader.passwordFailed)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func unlock() {
        guard !password.isEmpty else {
            return
        }
        reader.unlock(with: password)
        if reader.passwordFailed {
            password = ""
        }
    }
}
