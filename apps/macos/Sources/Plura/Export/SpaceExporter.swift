import AppKit
import PluraCore
import UniformTypeIdentifiers
import WebKit

nonisolated enum ExportFormat: Sendable {
    case html
    case pdf
    case bibtex

    var contentType: UTType {
        switch self {
        case .html: .html
        case .pdf: .pdf
        case .bibtex: UTType(filenameExtension: "bib") ?? .plainText
        }
    }

    var fileExtension: String {
        switch self {
        case .html: "html"
        case .pdf: "pdf"
        case .bibtex: "bib"
        }
    }
}

nonisolated enum ExportFailure: LocalizedError {
    case pageDidNotLoad
    case pdfWasNotWritten
    case nothingToExport

    var errorDescription: String? {
        switch self {
        case .pageDidNotLoad: String(localized: "The report could not be prepared for PDF.")
        case .pdfWasNotWritten: String(localized: "The PDF file could not be written.")
        case .nothingToExport: String(localized: "There are no papers to export yet.")
        }
    }
}

@MainActor
final class HTMLPDFRenderer: NSObject, WKNavigationDelegate {
    private var loading: CheckedContinuation<Void, any Error>?
    private var printing: CheckedContinuation<Bool, Never>?
    private var webView: WKWebView?
    private var window: NSWindow?

    private static let margin: CGFloat = 42

    private static var hiddenOrigin: CGPoint {
        let screens = NSScreen.screens
        let screen = screens.count > 1 ? screens[1] : screens.first
        let frame = screen?.visibleFrame ?? .zero
        return CGPoint(x: frame.minX + 40, y: frame.minY + 40)
    }

    func render(html: String, to destination: URL) async throws {
        let printInfo = NSPrintInfo()
        printInfo.topMargin = Self.margin
        printInfo.bottomMargin = Self.margin
        printInfo.leftMargin = Self.margin
        printInfo.rightMargin = Self.margin
        printInfo.horizontalPagination = .fit
        printInfo.verticalPagination = .automatic
        printInfo.isHorizontallyCentered = false
        printInfo.isVerticallyCentered = false
        printInfo.jobDisposition = .save
        printInfo.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = destination

        let pageFrame = NSRect(origin: .zero, size: printInfo.paperSize)
        let webView = WKWebView(frame: pageFrame)
        webView.navigationDelegate = self
        let window = NSWindow(
            contentRect: pageFrame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: true
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.isExcludedFromWindowsMenu = true
        window.setFrameOrigin(Self.hiddenOrigin)
        window.contentView = webView
        self.webView = webView
        self.window = window
        defer {
            webView.navigationDelegate = nil
            window.contentView = nil
            window.close()
            self.webView = nil
            self.window = nil
        }

        try await withCheckedThrowingContinuation { continuation in
            loading = continuation
            webView.loadHTMLString(html, baseURL: nil)
        }

        let operation = webView.printOperation(with: printInfo)
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        operation.view?.frame = pageFrame
        let succeeded = await withCheckedContinuation { continuation in
            printing = continuation
            operation.runModal(
                for: window,
                delegate: self,
                didRun: #selector(printOperationDidRun(_:success:contextInfo:)),
                contextInfo: nil
            )
        }
        guard succeeded, FileManager.default.fileExists(atPath: destination.path(percentEncoded: false))
        else {
            throw ExportFailure.pdfWasNotWritten
        }
    }

    @objc nonisolated private func printOperationDidRun(
        _ operation: NSPrintOperation,
        success: Bool,
        contextInfo: UnsafeMutableRawPointer?
    ) {
        Task { @MainActor in
            self.finishPrinting(success)
        }
    }

    private func finishPrinting(_ success: Bool) {
        printing?.resume(returning: success)
        printing = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loading?.resume()
        loading = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        loading?.resume(throwing: ExportFailure.pageDidNotLoad)
        loading = nil
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: any Error
    ) {
        loading?.resume(throwing: ExportFailure.pageDidNotLoad)
        loading = nil
    }
}

@MainActor
enum SpaceExporter {
    static func write(
        _ format: ExportFormat,
        client: VaultClient,
        spaceName: String,
        to destination: URL
    ) async throws {
        switch format {
        case .html:
            let html = try await reportHTML(client: client, spaceName: spaceName)
            try Data(html.utf8).write(to: destination, options: .atomic)
        case .pdf:
            let html = try await reportHTML(client: client, spaceName: spaceName)
            try await HTMLPDFRenderer().render(html: html, to: destination)
        case .bibtex:
            let bibtex = try await client.perform { try $0.exportBibtex(ids: nil) }
            guard !bibtex.isEmpty else {
                throw ExportFailure.nothingToExport
            }
            try Data(bibtex.utf8).write(to: destination, options: .atomic)
        }
    }

    static func chooseDestinationAndExport(_ format: ExportFormat, model: AppModel) async {
        guard let client = model.client else {
            return
        }
        let spaceName = model.currentSpaceName
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.contentType]
        panel.nameFieldStringValue = "\(spaceName).\(format.fileExtension)"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let destination = panel.url else {
            return
        }
        do {
            try await write(format, client: client, spaceName: spaceName, to: destination)
            NSWorkspace.shared.activateFileViewerSelecting([destination])
        } catch {
            model.alertMessage = describe(error)
        }
    }

    static func copyCitation(of objectID: String, model: AppModel) async {
        await copy(model: model) { try $0.citation(id: objectID) }
    }

    static func copyBibtex(of objectID: String, model: AppModel) async {
        await copy(model: model) { try $0.exportBibtex(ids: [objectID]) }
    }

    private static func copy(
        model: AppModel,
        text: @escaping @Sendable (Workspace) throws -> String
    ) async {
        guard let client = model.client else {
            return
        }
        do {
            let produced = try await client.perform(text)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(produced, forType: .string)
        } catch {
            model.alertMessage = describe(error)
        }
    }

    private static func reportHTML(client: VaultClient, spaceName: String) async throws -> String {
        let language = systemLanguage()
        return try await client.perform { try $0.exportHtml(title: spaceName, language: language) }
    }
}
