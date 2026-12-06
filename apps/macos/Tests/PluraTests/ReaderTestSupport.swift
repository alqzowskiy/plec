import AppKit
import Foundation
import PDFKit
import PluraCore
import Testing

@testable import Plura

struct ReaderTestFolder {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appending(path: "plura-reader-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func file(_ name: String) -> URL {
        url.appending(path: name, directoryHint: .notDirectory)
    }

    func contents() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false))) ?? []
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}

struct ReaderPaperPage {
    var heading: String?
    var paragraphs: [String]
}

enum ReaderTestPDF {
    static let samplePages = [
        ReaderPaperPage(
            heading: "Homogenization effects of large language models on human creative ideation",
            paragraphs: [
                "Barrett Anderson, Jash Shah, Max Kreminski",
                "Abstract. Large language models are now being used in a wide variety of contexts, including as creativity support tools. Different users tend to produce less semantically distinct ideas with ChatGPT than with an alternative tool, even when each user feels more creative.",
                "1 Introduction. Creativity support tools have a long history. We ask whether a widely used assistant narrows the space of ideas that people reach on their own, and how that narrowing shows up across a group rather than within a single person.",
                "We measure distance between ideas as one minus the cosine similarity of their embeddings, and we compare the spread of ideas produced with and without assistance.",
            ]
        ),
        ReaderPaperPage(
            heading: "2 Method",
            paragraphs: [
                "Participants wrote ideas for everyday objects. Each idea was embedded and compared with every other idea from the same condition.",
                "Ideas become more similar across users when a single assistant suggests the starting points, which we call homogenization at the group level.",
            ]
        ),
        ReaderPaperPage(
            heading: "3 Results",
            paragraphs: [
                "The assisted group produced fewer distinct clusters of ideas. Individual fluency went up while the diversity of the whole group went down.",
            ]
        ),
    ]

    static func textDocumentData(pages: [ReaderPaperPage] = samplePages) -> Data {
        render(pageCount: pages.count) { index, context in
            let page = pages[index]
            var top: CGFloat = 792 - 72
            if let heading = page.heading {
                top = draw(heading, font: NSFont(name: "Times New Roman Bold", size: 18), top: top, in: context)
                top -= 14
            }
            for paragraph in page.paragraphs {
                top = draw(paragraph, font: NSFont(name: "Times New Roman", size: 12), top: top, in: context)
                top -= 10
            }
        }
    }

    static func scannedDocumentData() -> Data {
        render(pageCount: 2) { _, context in
            context.setFillColor(NSColor(white: 0.25, alpha: 1).cgColor)
            for line in 0..<24 {
                let width = CGFloat(380 + (line * 37) % 90)
                context.fill(CGRect(x: 72, y: 700 - CGFloat(line) * 24, width: width, height: 9))
            }
        }
    }

    static func write(_ data: Data, to url: URL) throws {
        try data.write(to: url)
    }

    static func writeLocked(to url: URL, password: String) throws {
        let document = try #require(PDFDocument(data: textDocumentData()))
        let written = document.write(
            to: url,
            withOptions: [.userPasswordOption: password, .ownerPasswordOption: password + "-owner"]
        )
        #expect(written)
    }

    private static func draw(_ text: String, font: NSFont?, top: CGFloat, in context: CGContext) -> CGFloat {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font ?? NSFont.systemFont(ofSize: 12),
            .foregroundColor: NSColor.black,
        ]
        let string = NSAttributedString(string: text, attributes: attributes)
        let width: CGFloat = 612 - 144
        let height = ceil(
            string.boundingRect(
                with: CGSize(width: width, height: 1000),
                options: [.usesLineFragmentOrigin, .usesFontLeading]
            ).height
        )
        string.draw(
            with: CGRect(x: 72, y: top - height, width: width, height: height),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        return top - height
    }

    private static func render(pageCount: Int, drawing: (Int, CGContext) -> Void) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
            let context = CGContext(consumer: consumer, mediaBox: &box, nil)
        else {
            return Data()
        }
        for index in 0..<pageCount {
            context.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            drawing(index, context)
            NSGraphicsContext.restoreGraphicsState()
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    static func selection(of phrase: String, in document: PDFDocument) -> PDFSelection? {
        let pattern = phrase.split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }
            .joined(separator: "\\s+")
        guard let expression = try? NSRegularExpression(pattern: pattern) else {
            return nil
        }
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index), let text = page.string else {
                continue
            }
            let range = NSRange(text.startIndex..., in: text)
            if let match = expression.firstMatch(in: text, range: range) {
                return page.selection(for: match.range)
            }
        }
        return nil
    }
}

struct ReaderTestVault {
    let folder: ReaderTestFolder
    let client: VaultClient
    let paperID: String

    static func make(body: String = "Notes on the paper.\n", pdf: String? = nil) async throws -> ReaderTestVault {
        let folder = try ReaderTestFolder()
        let path = folder.url.path(percentEncoded: false)
        let workspace = try await Task.detached {
            try Workspace.open(path: path, language: .english, seedsStarterData: false)
        }.value
        let client = VaultClient(workspace: workspace)
        var fields = [Field(name: "year", value: .integer(value: 2024))]
        if let pdf {
            fields.append(Field(name: "pdf", value: .text(value: pdf)))
        }
        let draft = ObjectDraft(
            objectType: .paper,
            title: "Homogenization effects of large language models",
            fields: fields,
            tags: [],
            body: body
        )
        let created = try await client.perform { try $0.createObject(draft: draft) }
        return ReaderTestVault(folder: folder, client: client, paperID: created.id)
    }

    func attachmentURL(_ relative: String) -> URL {
        URL(fileURLWithPath: client.workspace.absolutePath(relative: relative))
    }

    func body() async throws -> String {
        let paperID = paperID
        return try await client.perform { try $0.getObject(id: paperID) }.body
    }

    func remove() {
        folder.remove()
    }
}

struct ReaderTestWindow {
    let window: NSWindow
    let size: CGSize

    static var targetScreen: NSScreen? {
        let screens = NSScreen.screens
        return screens.count > 1 ? screens[1] : screens.first
    }

    init(size requested: CGSize, appearance: NSAppearance.Name, content: some View) {
        let visible = Self.targetScreen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let size = CGSize(
            width: min(requested.width, visible.width - 80),
            height: min(requested.height, visible.height - 120)
        )
        self.size = size
        let hosting = NSHostingView(rootView: content)
        hosting.sceneBridgingOptions = [.all]
        let topLeft = CGPoint(x: visible.minX + 40, y: visible.maxY - 40)
        window = NSWindow(
            contentRect: NSRect(x: topLeft.x, y: topLeft.y - size.height, width: size.width, height: size.height),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.contentMinSize = size
        window.contentMaxSize = size
        window.contentView = hosting
        window.setContentSize(size)
        window.setFrameTopLeftPoint(topLeft)
        window.orderFrontRegardless()
    }

    var isOnTargetScreen: Bool {
        guard let target = Self.targetScreen else {
            return true
        }
        return target.frame.contains(window.frame)
    }

    func settle(_ duration: Duration = .milliseconds(900)) async {
        try? await Task.sleep(for: duration)
    }

    func image() -> NSBitmapImageRep? {
        guard let frameView = window.contentView?.superview else {
            return nil
        }
        frameView.layoutSubtreeIfNeeded()
        guard let bitmap = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds) else {
            return nil
        }
        frameView.cacheDisplay(in: frameView.bounds, to: bitmap)
        return bitmap
    }

    func write(_ bitmap: NSBitmapImageRep, named name: String) throws {
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        try FileManager.default.createDirectory(at: SnapshotStore.folder, withIntermediateDirectories: true)
        try data.write(to: SnapshotStore.folder.appending(path: "\(name).png"))
    }

    func write(named name: String) throws {
        try write(try #require(image()), named: name)
    }

    func close() {
        window.orderOut(nil)
        window.close()
    }
}

enum ReaderTestDefaults {
    static let suiteName = "plura-reader-tests"

    static func make() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: suiteName))
    }

    static func forget(objectID: String, in defaults: UserDefaults) {
        defaults.removeObject(forKey: ReaderPositionStore.key(for: objectID))
    }
}
