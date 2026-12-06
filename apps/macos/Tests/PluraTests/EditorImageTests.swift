import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import Plura

enum EditorTestImages {
    static func png(width: Int, height: Int, dpi: Double = 72) -> Data {
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let colors = [
            CGColor(red: 0.36, green: 0.52, blue: 0.95, alpha: 1),
            CGColor(red: 0.62, green: 0.38, blue: 0.92, alpha: 1),
        ] as CFArray
        let gradient = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1])!
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: width, y: height), options: [])
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.85))
        for index in 0..<6 {
            let barHeight = CGFloat(height) * CGFloat(index + 2) / 10
            context.fill(CGRect(x: CGFloat(width) * (0.12 + CGFloat(index) * 0.13), y: CGFloat(height) * 0.12, width: CGFloat(width) * 0.08, height: barHeight))
        }
        let image = context.makeImage()!
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    static func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "plura-editor-images-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    static func write(_ data: Data, to relative: String, in folder: URL) throws {
        let url = folder.appending(path: relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }
}

@Suite
struct EditorImageSyntaxTests {
    private func reference(_ text: String) -> MarkdownImageReference? {
        MarkdownInlineScanner.scan(text).compactMap(\.image).first
    }

    @Test
    func markdownImageKeepsAltTextAndDestination() {
        let spans = MarkdownInlineScanner.scan("see ![A chart](assets/chart.png \"Title\") here")
        #expect(spans.map(\.kind) == [.image(MarkdownImageReference(source: "assets/chart.png", alt: "A chart", width: nil, isEmbed: false))])
        #expect(spans[0].range == NSRange(location: 4, length: 36))
        #expect(spans[0].contentRange == NSRange(location: 6, length: 7))
    }

    @Test
    func markdownImageAcceptsEmptyAltWidthHintsAndAngleBrackets() {
        #expect(reference("![](a%20b.png)") == MarkdownImageReference(source: "a%20b.png", alt: "", width: nil, isEmbed: false))
        #expect(reference("![Chart|300](<my chart.png>)") == MarkdownImageReference(source: "my chart.png", alt: "Chart", width: 300, isEmbed: false))
        #expect(reference("![a|b](x.png)")?.alt == "a|b")
    }

    @Test
    func obsidianEmbedsBecomeImagesOnlyForImageFiles() {
        #expect(reference("![[image.png]]") == MarkdownImageReference(source: "image.png", alt: "", width: nil, isEmbed: true))
        #expect(reference("![[image.png|300]]")?.width == 300)
        #expect(reference("![[image.png|300x200]]")?.width == 300)
        #expect(reference("![[Folder/Shot.PNG|a caption]]") == MarkdownImageReference(source: "Folder/Shot.PNG", alt: "a caption", width: nil, isEmbed: true))
        #expect(MarkdownInlineScanner.scan("![[Note]]").map(\.kind) == [.wikilink(target: "Note", isEmbed: true)])
        #expect(MarkdownInlineScanner.scan("![[Paper.pdf]]").map(\.kind) == [.wikilink(target: "Paper.pdf", isEmbed: true)])
    }

    @Test
    func plainLinksAndCodeAreNotImages() {
        #expect(MarkdownInlineScanner.scan("[text](a.png)").map(\.kind) == [.link(destination: "a.png")])
        #expect(MarkdownInlineScanner.scan("`![x](a.png)`").map(\.kind) == [.code])
        #expect(MarkdownInlineScanner.scan("! [x](a.png)").map(\.kind) == [.link(destination: "a.png")])
    }

    @Test
    func remoteSourcesAreRecognized() {
        #expect(reference("![x](https://example.org/a.png)")?.isRemote == true)
        #expect(reference("![x](data:image/png;base64,AAAA)")?.isRemote == true)
        #expect(reference("![x](assets/a.png)")?.isRemote == false)
        #expect(reference("![x](file:///tmp/a.png)")?.isRemote == false)
        #expect(reference("![[C:image.png]]")?.isRemote == false)
    }

    @Test
    func wikilinkTargetDropsAnEscapedAliasPipe() {
        #expect(MarkdownInlineScanner.wikilinkTarget(fromInner: "Note\\|alias") == "Note")
    }
}

@Suite
struct EditorImagePathTests {
    private let base = URL(filePath: "/tmp/space", directoryHint: .isDirectory)

    private func markdown(_ source: String) -> MarkdownImageReference {
        MarkdownImageReference(source: source, alt: "", width: nil, isEmbed: false)
    }

    @Test
    func localPathsResolveAgainstTheBaseFolder() {
        #expect(MarkdownImagePath.localURL(for: markdown("assets/a%20b.png"), base: base)?.path == "/tmp/space/assets/a b.png")
        #expect(MarkdownImagePath.localURL(for: markdown("./x.png"), base: base)?.path == "/tmp/space/x.png")
        #expect(MarkdownImagePath.localURL(for: markdown("../shared/x.png"), base: base)?.path == "/tmp/shared/x.png")
        #expect(MarkdownImagePath.localURL(for: markdown("/abs/x.png"), base: base)?.path == "/abs/x.png")
        #expect(MarkdownImagePath.localURL(for: markdown("file:///abs/y.png"), base: base)?.path == "/abs/y.png")
        #expect(MarkdownImagePath.localURL(for: markdown("https://e.org/x.png"), base: base) == nil)
        #expect(MarkdownImagePath.localURL(for: markdown("x.png"), base: nil) == nil)
        let embed = MarkdownImageReference(source: "Folder/a b.png", alt: "", width: nil, isEmbed: true)
        #expect(MarkdownImagePath.localURL(for: embed, base: base)?.path == "/tmp/space/Folder/a b.png")
    }

    @Test
    func markupEncodesSpacesAndParentheses() {
        #expect(MarkdownImagePath.markup(forPath: "assets/a b (1).png") == "![](assets/a%20b%20%281%29.png)")
        #expect(MarkdownImagePath.markup(forPath: "assets/plain.png") == "![](assets/plain.png)")
    }

    @Test
    func embedsWithoutAFolderAreFoundByNameUnderTheBaseFolder() async throws {
        let folder = try EditorTestImages.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try EditorTestImages.write(EditorTestImages.png(width: 8, height: 8), to: "attachments/deep/figure one.png", in: folder)
        try EditorTestImages.write(EditorTestImages.png(width: 8, height: 8), to: ".hidden/secret.png", in: folder)
        let embed = MarkdownImageReference(source: "Figure One.png", alt: "", width: nil, isEmbed: true)
        let found = await MarkdownImagePath.resolve(embed, base: folder)
        #expect(found?.lastPathComponent == "figure one.png")
        #expect(found?.deletingLastPathComponent().lastPathComponent == "deep")
        let moved = MarkdownImageReference(source: "old/figure one.png", alt: "", width: nil, isEmbed: false)
        #expect(await MarkdownImagePath.resolve(moved, base: folder)?.lastPathComponent == "figure one.png")
        let hidden = MarkdownImageReference(source: "secret.png", alt: "", width: nil, isEmbed: true)
        #expect(await MarkdownImagePath.resolve(hidden, base: folder) == nil)
        let absent = MarkdownImageReference(source: "nowhere.png", alt: "", width: nil, isEmbed: true)
        #expect(await MarkdownImagePath.resolve(absent, base: folder) == nil)
    }
}

@MainActor
@Suite
struct EditorImageStoreTests {
    @Test
    func storeDownsamplesAndCapsImagesToTheTextWidth() async throws {
        let folder = try EditorTestImages.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try EditorTestImages.write(EditorTestImages.png(width: 2400, height: 1200), to: "big.png", in: folder)
        try EditorTestImages.write(EditorTestImages.png(width: 400, height: 200, dpi: 144), to: "retina.png", in: folder)
        let store = MarkdownImageStore()
        store.baseURL = folder
        let big = MarkdownImageReference(source: "big.png", alt: "", width: nil, isEmbed: false)
        if case .loading = store.state(for: big, maxWidth: 600) {} else { Issue.record("expected a loading state first") }
        await store.waitForPendingLoads()
        guard case .ready(let image) = store.state(for: big, maxWidth: 600) else {
            Issue.record("image did not load")
            return
        }
        #expect(image.size == CGSize(width: 600, height: 300))

        let hinted = MarkdownImageReference(source: "big.png", alt: "", width: 200, isEmbed: true)
        _ = store.state(for: hinted, maxWidth: 600)
        await store.waitForPendingLoads()
        if case .ready(let small) = store.state(for: hinted, maxWidth: 600) {
            #expect(small.size == CGSize(width: 200, height: 100))
        } else {
            Issue.record("hinted image did not load")
        }

        let retina = MarkdownImageReference(source: "retina.png", alt: "", width: nil, isEmbed: false)
        _ = store.state(for: retina, maxWidth: 600)
        await store.waitForPendingLoads()
        if case .ready(let point) = store.state(for: retina, maxWidth: 600) {
            #expect(point.size == CGSize(width: 200, height: 100))
        } else {
            Issue.record("retina image did not load")
        }

        let missing = MarkdownImageReference(source: "missing.png", alt: "", width: nil, isEmbed: false)
        _ = store.state(for: missing, maxWidth: 600)
        await store.waitForPendingLoads()
        if case .missing = store.state(for: missing, maxWidth: 600) {} else { Issue.record("expected a missing state") }
    }

    @Test
    func renderedLineShowsTheImageAwayFromTheCaretAndSourceOnIt() async throws {
        let folder = try EditorTestImages.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try EditorTestImages.write(EditorTestImages.png(width: 300, height: 150), to: "assets/plot.png", in: folder)
        let controller = MarkdownEditorController()
        controller.textView.frame = NSRect(x: 0, y: 0, width: 600, height: 100)
        controller.imageBaseURL = folder
        controller.setText("Intro\n![Plot](assets/plot.png)\n![x](https://example.org/a.png)")
        await controller.imageStore.waitForPendingLoads()
        controller.performDeferredWork()
        let line = controller.structure.fullRange(ofLine: 1)
        let rendered = try #require(controller.paragraph(for: line)?.attributedString)
        let attachment = rendered.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment
        #expect(attachment?.image?.size == CGSize(width: 300, height: 150))
        #expect(rendered.length == (controller.textView.string as NSString).substring(with: line).utf16.count)
        let remote = try #require(controller.paragraph(for: controller.structure.fullRange(ofLine: 2))?.attributedString)
        let pill = remote.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment
        #expect(pill?.image?.size.height == MarkdownImagePlaceholder.height)

        controller.textView.setSelectedRange(NSRange(location: line.location + 3, length: 0))
        let revealed = try #require(controller.paragraph(for: line)?.attributedString)
        #expect(revealed.attribute(.attachment, at: 0, effectiveRange: nil) == nil)
        #expect(revealed.string.hasPrefix("![Plot]"))
    }
}

@MainActor
@Suite(.serialized)
struct EditorImageImportTests {
    private func makePasteboard() -> NSPasteboard {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("plura-editor-tests-\(UUID().uuidString)"))
        pasteboard.clearContents()
        return pasteboard
    }

    @Test
    func pastedImageGoesThroughTheImporterAndUndoesInOneStep() async throws {
        let controller = MarkdownEditorController()
        controller.textView.frame = NSRect(x: 0, y: 0, width: 600, height: 100)
        controller.setText("Before ")
        controller.textView.setSelectedRange(NSRange(location: 7, length: 0))
        var received: [ImageImport] = []
        controller.onImportImage = { item in
            received.append(item)
            return "assets/pasted image.png"
        }
        let pasteboard = makePasteboard()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setData(EditorTestImages.png(width: 4, height: 4), forType: .png)
        let undo = try #require(controller.textView.undoManager)
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        #expect(controller.importImages(from: pasteboard))
        await controller.pendingImport?.value
        undo.endUndoGrouping()
        #expect(controller.textView.string == "Before ![](assets/pasted%20image.png)")
        #expect(controller.currentText == controller.textView.string)
        #expect(received.count == 1)
        #expect(received.first?.contentType == .png)
        #expect(received.first?.suggestedFileName.hasSuffix(".png") == true)
        undo.undo()
        #expect(controller.textView.string == "Before ")
    }

    @Test
    func tiffDataIsConvertedToPNGAndFilesKeepTheirNames() async throws {
        let folder = try EditorTestImages.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let png = EditorTestImages.png(width: 6, height: 6)
        let tiff = try #require(NSBitmapImageRep(data: png)?.tiffRepresentation)
        let tiffImport = MarkdownImagePasteboard.makeImport(.data(tiff, .tiff), stamp: "20261206120000", pastedName: "Pasted image")
        #expect(tiffImport?.contentType == .png)
        #expect(tiffImport?.suggestedFileName == "Pasted image 20261206120000.png")
        #expect(tiffImport.flatMap { NSBitmapImageRep(data: $0.data) }?.pixelsWide == 6)

        try EditorTestImages.write(png, to: "Screen Shot.png", in: folder)
        let fileImport = MarkdownImagePasteboard.makeImport(.file(folder.appending(path: "Screen Shot.png")), stamp: "x", pastedName: "y")
        #expect(fileImport?.suggestedFileName == "Screen Shot.png")
        #expect(fileImport?.data == png)
    }

    @Test
    func pasteFallsThroughWithoutAnImporterOrWhenTextComesFirst() {
        let controller = MarkdownEditorController()
        controller.setText("x")
        let pasteboard = makePasteboard()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setData(EditorTestImages.png(width: 4, height: 4), forType: .png)
        #expect(!controller.importImages(from: pasteboard))
        #expect(!controller.canImportImages(from: pasteboard))

        controller.onImportImage = { _ in "never.png" }
        #expect(controller.canImportImages(from: pasteboard))
        pasteboard.clearContents()
        pasteboard.declareTypes([.string, .png], owner: nil)
        pasteboard.setString("copied words", forType: .string)
        pasteboard.setData(EditorTestImages.png(width: 4, height: 4), forType: .png)
        #expect(!controller.importImages(from: pasteboard))
        #expect(controller.textView.string == "x")
    }
}
