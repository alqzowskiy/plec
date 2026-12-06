import AppKit
import SwiftUI
import Testing

@testable import Plura

private struct HostedEditorView: NSViewRepresentable {
    let view: NSView

    func makeNSView(context: Context) -> NSView { view }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

@MainActor
@Suite(.serialized)
struct EditorSnapshotTests {
    static let note = """
        ## Results

        Each model ran **three** times; numbers are the mean.

        | Model | Accuracy | Notes |
        |:------|---------:|:-----:|
        | Baseline | 71.2% | `seed=1` |
        | Ours | **84.5%** | see [[Main hypothesis]] |
        | Ablation without the retrieval step and the reranker | 79.0% | $p < 0.05$ |

        ![Figure 1|420](assets/figure.png)

        ![[figure.png|180]]

        ![Remote chart](https://example.org/chart.png) and ![[missing.png]]
        """

    static func expectOnSecondaryScreen(_ window: NSWindow) {
        let screens = NSScreen.screens
        guard screens.count > 1 else { return }
        #expect(screens[1].frame.contains(window.frame))
        #expect(!screens[0].frame.intersects(window.frame))
    }

    private func makeFolder() throws -> URL {
        let folder = try EditorTestImages.temporaryFolder()
        try EditorTestImages.write(EditorTestImages.png(width: 1600, height: 800, dpi: 144), to: "assets/figure.png", in: folder)
        return folder
    }

    @Test
    func noteWithATableAndImagesRendersInBothAppearances() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let window = SnapshotWindow(
                size: CGSize(width: 820, height: 860),
                appearance: appearance,
                content: ScrollView {
                    MarkdownEditor(
                        text: .constant(Self.note),
                        linkSuggestions: { _ in [] },
                        onOpenLink: { _ in },
                        imageBaseURL: folder
                    )
                    .frame(width: 720)
                    .padding(.horizontal, 50)
                    .padding(.vertical, 40)
                }
                .background(Color(nsColor: .textBackgroundColor))
            )
            Self.expectOnSecondaryScreen(window.window)
            await window.settle(.milliseconds(1500))
            let bitmap = try #require(window.image())
            #expect(bitmap.pixelsWide >= 820)
            window.write(named: "editor-table-image-\(suffix)")
            window.close()
        }
    }

    @Test
    func tableSourceIsRevealedWhileTheCaretIsInside() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let controller = MarkdownEditorController()
            controller.imageBaseURL = folder
            controller.setText(Self.note)
            let window = SnapshotWindow(
                size: CGSize(width: 820, height: 860),
                appearance: appearance,
                content: HostedEditorView(view: controller.textView)
                    .frame(width: 720, height: 780, alignment: .top)
                    .padding(.horizontal, 50)
                    .padding(.vertical, 40)
                    .background(Color(nsColor: .textBackgroundColor))
            )
            Self.expectOnSecondaryScreen(window.window)
            await window.settle(.milliseconds(300))
            let header = controller.structure.fullRange(ofLine: 4)
            window.window.makeFirstResponder(controller.textView)
            controller.textView.setSelectedRange(NSRange(location: header.location + 4, length: 0))
            controller.performTableCommand(.format)
            controller.performDeferredWork()
            await window.settle(.milliseconds(900))
            #expect(controller.isSelectionInTable)
            window.write(named: "editor-table-source-\(suffix)")
            window.close()
        }
    }
}

@MainActor
@Suite(.serialized)
struct EditorPerformanceTests {
    static func longNote(tables: Int, images: Int, lines: Int) -> String {
        var parts: [String] = []
        var tableCount = 0
        var imageCount = 0
        var index = 0
        while parts.count < lines {
            index += 1
            if parts.count >= (tableCount + 1) * 95, tableCount < tables {
                tableCount += 1
                parts.append("")
                parts.append("| Run | Score | Comment |")
                parts.append("|:----|------:|:--------|")
                for row in 0..<6 {
                    parts.append("| r\(row) | \(row * 7).5 | **ok** with `code` and [[Link \(row)]] |")
                }
                parts.append("")
            } else if parts.count >= (imageCount + 1) * 62, imageCount < images {
                imageCount += 1
                parts.append(imageCount % 2 == 0 ? "![[shot-\(imageCount % 5).png|320]]" : "![Shot](assets/shot-\(imageCount % 5).png)")
            } else if index % 9 == 0 {
                parts.append("## Section \(index)")
            } else {
                parts.append("Line \(index) with some *emphasis*, a [[Wikilink]] and plain words to wrap around the page.")
            }
        }
        return parts.joined(separator: "\n")
    }

    private struct Timing {
        let load: Duration
        let average: Duration
        let worst: Duration
    }

    private func measureTyping(in note: String, folder: URL) async -> Timing {
        let controller = MarkdownEditorController()
        controller.textView.frame = NSRect(x: 0, y: 0, width: 720, height: 100)
        controller.imageBaseURL = folder
        let clock = ContinuousClock()
        let load = clock.measure {
            controller.setText(note)
        }
        await controller.imageStore.waitForPendingLoads(timeout: .seconds(10))
        controller.performDeferredWork()
        var targets = [controller.structure.fullRange(ofLine: 1000).location + 4]
        if let tableRow = controller.structure.contexts.firstIndex(of: .tableRow) {
            targets.append(controller.structure.fullRange(ofLine: tableRow).location + 3)
        }
        var keystrokes: [Duration] = []
        for target in targets {
            controller.textView.setSelectedRange(NSRange(location: target, length: 0))
            controller.performDeferredWork()
            var local: [Duration] = []
            for character in "typing" {
                local.append(
                    clock.measure {
                        controller.textView.insertText(String(character), replacementRange: controller.textView.selectedRange())
                        controller.performDeferredWork()
                    }
                )
            }
            print("editor-performance target=\(target) average=\(local.reduce(Duration.zero, +) / local.count)")
            keystrokes += local
        }
        return Timing(
            load: load,
            average: keystrokes.reduce(Duration.zero, +) / keystrokes.count,
            worst: keystrokes.max() ?? .zero
        )
    }

    @Test
    func typingInALongNoteWithTablesAndImagesStaysFast() async throws {
        let folder = try EditorTestImages.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        for index in 0..<5 {
            try EditorTestImages.write(EditorTestImages.png(width: 1200, height: 700), to: "assets/shot-\(index).png", in: folder)
        }
        let rich = Self.longNote(tables: 20, images: 30, lines: 2000)
        let structure = MarkdownStructure(rich)
        #expect(structure.lineCount >= 2000)
        #expect(structure.contexts.filter { $0 == .tableHeader }.count == 20)
        #expect(rich.components(separatedBy: "![").count - 1 == 30)
        let plain = await measureTyping(in: Self.longNote(tables: 0, images: 0, lines: 2000), folder: folder)
        let timing = await measureTyping(in: rich, folder: folder)
        print("editor-performance plain load=\(plain.load) average=\(plain.average) worst=\(plain.worst)")
        print("editor-performance rich load=\(timing.load) average=\(timing.average) worst=\(timing.worst)")
        #expect(timing.average < .milliseconds(40))
        #expect(timing.worst < .milliseconds(150))
    }
}
