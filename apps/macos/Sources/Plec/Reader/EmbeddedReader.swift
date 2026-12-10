import AppKit
import SwiftUI

struct EmbeddedReader: View {
    @State private var reader: ReaderModel
    let canDownload: Bool
    let onDownload: () -> Void
    let onAttach: () -> Void
    let onDropPDF: (URL) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    init(
        objectID: String,
        client: VaultClient,
        defaults: UserDefaults = .standard,
        canDownload: Bool,
        onDownload: @escaping () -> Void,
        onAttach: @escaping () -> Void,
        onDropPDF: @escaping (URL) -> Void
    ) {
        self.init(
            reader: ReaderModel(objectID: objectID, client: client, defaults: defaults, presentation: .embedded),
            canDownload: canDownload,
            onDownload: onDownload,
            onAttach: onAttach,
            onDropPDF: onDropPDF
        )
    }

    init(
        reader: ReaderModel,
        canDownload: Bool,
        onDownload: @escaping () -> Void,
        onAttach: @escaping () -> Void,
        onDropPDF: @escaping (URL) -> Void
    ) {
        _reader = State(initialValue: reader)
        self.canDownload = canDownload
        self.onDownload = onDownload
        self.onAttach = onAttach
        self.onDropPDF = onDropPDF
    }

    var body: some View {
        content
            .task {
                if reader.phase == .loading {
                    await reader.load()
                }
            }
            .onDisappear {
                reader.stop()
            }
            .onChange(of: model.objectsVersion) {
                Task {
                    await reader.objectMayHaveChanged()
                }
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
            VStack(spacing: 0) {
                EmbeddedReaderBar(reader: reader, onOpenWindow: openInWindow)
                Hairline()
                ReaderDocumentPane(reader: reader)
            }
        case .locked:
            ReaderPasswordView(reader: reader)
        case .noFile:
            offer(
                symbol: canDownload ? "arrow.down.doc" : "doc.badge.plus",
                title: ReaderStrings.Pane.noPDFTitle,
                message: canDownload ? ReaderStrings.Pane.noPDFArxivMessage : ReaderStrings.Pane.noPDFMessage
            )
        case .missing(let path):
            offer(
                symbol: "doc.questionmark",
                title: ReaderStrings.States.missingTitle,
                message: ReaderStrings.States.missingMessage(path)
            )
        case .notPDF(let name):
            EmptyStateView(
                symbol: "exclamationmark.triangle",
                title: ReaderStrings.States.notPDFTitle,
                message: ReaderStrings.States.notPDFMessage(name),
                actionTitle: ReaderStrings.Pane.attachPDF,
                action: onAttach
            )
            .acceptsDroppedPDF(onDropPDF)
        case .unavailable:
            EmptyStateView(
                symbol: "doc.text.magnifyingglass",
                title: ReaderStrings.States.unavailableTitle,
                message: ReaderStrings.States.unavailableMessage
            )
        }
    }

    private func offer(symbol: String, title: String, message: String) -> some View {
        EmptyStateView(
            symbol: symbol,
            title: title,
            message: message,
            actionTitle: canDownload ? ReaderStrings.Pane.downloadPDF : ReaderStrings.Pane.attachPDF,
            action: canDownload ? onDownload : onAttach,
            secondaryTitle: canDownload ? ReaderStrings.Pane.attachPDF : nil,
            secondaryAction: canDownload ? onAttach : nil
        )
        .acceptsDroppedPDF(onDropPDF)
    }

    private func openInWindow() {
        openWindow(id: ReaderWindow.id, value: ReaderTarget(objectID: reader.objectID, spacePath: model.vaultPath))
    }
}

struct EmbeddedReaderBar: View {
    @Bindable var reader: ReaderModel
    let onOpenWindow: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            ReaderPageField(reader: reader)
                .font(.callout)
            Spacer(minLength: 8)
            PaneIconButton(title: ReaderStrings.Toolbar.zoomOut, symbol: "minus.magnifyingglass") {
                reader.zoomOut()
            }
            PaneIconButton(title: ReaderStrings.Toolbar.zoomIn, symbol: "plus.magnifyingglass") {
                reader.zoomIn()
            }
            PaneIconButton(title: ReaderStrings.Toolbar.fitWidth, symbol: "arrow.left.and.right", isOn: reader.isFitWidth) {
                if reader.isFitWidth {
                    reader.actualSize()
                } else {
                    reader.fitWidth()
                }
            }
            PaneSeparator()
            highlightMenu
            PaneIconButton(title: ReaderStrings.Toolbar.addToNoteHelp, symbol: "text.quote") {
                Task {
                    await reader.addSelectionToNote()
                }
            }
            .disabled(!reader.canQuoteSelection)
            PaneSeparator()
            PaneIconButton(title: ReaderStrings.Toolbar.findHelp, symbol: "magnifyingglass", isOn: reader.isFindVisible) {
                if reader.isFindVisible {
                    reader.closeFind()
                } else {
                    reader.showFind()
                }
            }
            PaneIconButton(title: ReaderStrings.Pane.openInWindow, symbol: "arrow.up.left.and.arrow.down.right") {
                onOpenWindow()
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .frame(height: 40)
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
            PaneIconLabel(symbol: "highlighter")
        } primaryAction: {
            reader.highlightSelection()
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .modifier(PaneIconTint(isOn: false))
        .help(ReaderStrings.Toolbar.highlightHelp)
        .accessibilityLabel(ReaderStrings.Toolbar.highlight)
        .disabled(!reader.canHighlightSelection)
    }
}

struct PaneIconLabel: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 13, weight: .medium))
            .frame(width: 28, height: 26)
            .contentShape(Rectangle())
    }
}

struct PaneIconTint: ViewModifier {
    let isOn: Bool
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content.foregroundStyle(
            isEnabled ? (isOn ? Palette.textPrimary : Palette.textSecondary) : Palette.textTertiary
        )
    }
}

struct PaneIconButton: View {
    let title: String
    let symbol: String
    var isOn = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            PaneIconLabel(symbol: symbol)
        }
        .buttonStyle(.plain)
        .modifier(PaneIconTint(isOn: isOn))
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

struct PaneSeparator: View {
    var body: some View {
        Rectangle()
            .fill(Palette.line)
            .frame(width: 1, height: 16)
            .padding(.horizontal, 5)
            .accessibilityHidden(true)
    }
}
