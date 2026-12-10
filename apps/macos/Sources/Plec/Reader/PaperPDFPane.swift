import AppKit
import PlecCore
import SwiftUI
import UniformTypeIdentifiers

nonisolated enum PDFSlot: Equatable {
    case reader(String)
    case waiting
    case downloading(PDFDownloadProgress)
    case failed(String)
    case offerDownload
    case offerAttach

    static func resolve(attachment: String, arxivID: String, download: PDFDownloadState?) -> PDFSlot {
        let attachment = attachment.trimmingCharacters(in: .whitespacesAndNewlines)
        switch download {
        case .waiting:
            return .waiting
        case .downloading(let progress):
            return .downloading(progress)
        case .failed(let reason) where attachment.isEmpty:
            return .failed(reason)
        case .failed, nil:
            break
        }
        if !attachment.isEmpty {
            return .reader(attachment)
        }
        return arxivID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .offerAttach : .offerDownload
    }
}

nonisolated enum PDFFiles {
    static func isPDF(_ url: URL) -> Bool {
        guard url.isFileURL else {
            return false
        }
        return UTType(filenameExtension: url.pathExtension)?.conforms(to: .pdf) == true
    }

    static func firstPDF(in urls: [URL]) -> URL? {
        urls.first(where: isPDF)
    }

    static func sizeText(_ progress: PDFDownloadProgress) -> String {
        guard progress.received > 0 else {
            return ""
        }
        let received = ByteCountFormatter.string(fromByteCount: Int64(progress.received), countStyle: .file)
        guard let total = progress.total, total >= progress.received else {
            return received
        }
        let whole = ByteCountFormatter.string(fromByteCount: Int64(total), countStyle: .file)
        return ReaderStrings.Pane.received(received, of: whole)
    }

    @MainActor
    static func choose() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.pdf]
        guard panel.runModal() == .OK else {
            return nil
        }
        return panel.url
    }
}

struct PDFDropTarget: ViewModifier {
    let onDrop: (URL) -> Void
    @State private var isTargeted = false

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .dropDestination(for: URL.self) { urls, _ in
                guard let file = PDFFiles.firstPDF(in: urls) else {
                    return false
                }
                onDrop(file)
                return true
            } isTargeted: { targeted in
                withAnimation(Motion.quick) {
                    isTargeted = targeted
                }
            }
            .overlay {
                if isTargeted {
                    RoundedRectangle(cornerRadius: Metrics.cornerLarge, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.6), lineWidth: 1.5)
                        .padding(14)
                        .allowsHitTesting(false)
                }
            }
    }
}

extension View {
    func acceptsDroppedPDF(_ onDrop: @escaping (URL) -> Void) -> some View {
        modifier(PDFDropTarget(onDrop: onDrop))
    }
}

extension EnvironmentValues {
    @Entry var readerDefaults: UserDefaults = .standard
}

struct PaperPDFPane: View {
    let editor: ObjectEditorModel
    let client: VaultClient
    @Environment(AppModel.self) private var model
    @Environment(\.readerDefaults) private var readerDefaults

    private var slot: PDFSlot {
        PDFSlot.resolve(
            attachment: editor.text("pdf"),
            arxivID: editor.text("arxiv_id"),
            download: model.pdfDownloads.state(for: editor.objectID)
        )
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(ReaderStrings.Pane.label)
    }

    @ViewBuilder
    private var content: some View {
        switch slot {
        case .reader(let attachment):
            EmbeddedReader(
                objectID: editor.objectID,
                client: client,
                defaults: readerDefaults,
                canDownload: !editor.text("arxiv_id").isEmpty,
                onDownload: download,
                onAttach: attach,
                onDropPDF: attach(_:)
            )
            .id("\(attachment)#\(model.pdfDownloads.completions(for: editor.objectID))")
        case .waiting:
            PDFDownloadProgressView(progress: nil)
        case .downloading(let progress):
            PDFDownloadProgressView(progress: progress)
        case .failed(let reason):
            EmptyStateView(
                symbol: "exclamationmark.triangle",
                title: ReaderStrings.Pane.failedTitle,
                message: ReaderStrings.Pane.failedMessage + "\n" + reason,
                actionTitle: ReaderStrings.Pane.tryAgain,
                action: download,
                secondaryTitle: ReaderStrings.Pane.attachPDF,
                secondaryAction: attach
            )
            .acceptsDroppedPDF(attach(_:))
        case .offerDownload:
            EmptyStateView(
                symbol: "arrow.down.doc",
                title: ReaderStrings.Pane.noPDFTitle,
                message: ReaderStrings.Pane.noPDFArxivMessage,
                actionTitle: ReaderStrings.Pane.downloadPDF,
                action: download,
                secondaryTitle: ReaderStrings.Pane.attachPDF,
                secondaryAction: attach
            )
            .acceptsDroppedPDF(attach(_:))
        case .offerAttach:
            EmptyStateView(
                symbol: "doc.badge.plus",
                title: ReaderStrings.Pane.noPDFTitle,
                message: ReaderStrings.Pane.noPDFMessage,
                actionTitle: ReaderStrings.Pane.attachPDF,
                action: attach
            )
            .acceptsDroppedPDF(attach(_:))
        }
    }

    private func download() {
        model.fetchPDFs(of: [editor.objectID])
    }

    private func attach() {
        guard let file = PDFFiles.choose() else {
            return
        }
        attach(file)
    }

    private func attach(_ file: URL) {
        let editor = editor
        Task {
            await editor.attachPDF(from: file)
        }
    }
}

struct PDFDownloadProgressView: View {
    let progress: PDFDownloadProgress?

    private var sizeText: String {
        progress.map(PDFFiles.sizeText) ?? ""
    }

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "arrow.down.doc")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            VStack(spacing: 10) {
                Text(progress == nil ? ReaderStrings.Pane.waitingTitle : ReaderStrings.Pane.downloadingTitle)
                    .font(.title3.weight(.semibold))
                if let progress {
                    Group {
                        if let fraction = progress.fraction {
                            ProgressView(value: fraction)
                        } else {
                            ProgressView()
                        }
                    }
                    .progressViewStyle(.linear)
                    .frame(width: 220)
                    .accessibilityLabel(ReaderStrings.Pane.downloadingTitle)
                    Text(sizeText.isEmpty ? " " : sizeText)
                        .font(.callout)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                } else {
                    Text(ReaderStrings.Pane.waitingMessage)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
