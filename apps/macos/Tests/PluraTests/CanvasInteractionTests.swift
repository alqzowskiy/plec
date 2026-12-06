import AppKit
import PluraCore
import SwiftUI
import Testing

@testable import Plura

@MainActor
final class CanvasHarness {
    let window: NSWindow
    let view: BoardCanvasView
    let recorder = CommitRecorder()
    var openedObjects: [String] = []
    private var revision = 0

    init(nodes: [BoardNode], edges: [BoardEdge] = []) {
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        view = BoardCanvasView(factory: CanvasSamples.factory())
        view.frame = CGRect(x: 0, y: 0, width: 1000, height: 700)
        window.contentView = view
        window.undoManager?.groupsByEvent = false
        view.commitHandler = { [recorder] nodes, edges in recorder.record(nodes, edges) }
        view.openObjectHandler = { [weak self] id in self?.openedObjects.append(id) }
        load(nodes: nodes, edges: edges)
        view.setViewport(CanvasViewport(origin: .zero, scale: 1))
    }

    var undoManager: UndoManager {
        window.undoManager ?? UndoManager()
    }

    var content: BoardContent {
        view.editor.content
    }

    func load(nodes: [BoardNode], edges: [BoardEdge]) {
        revision += 1
        view.apply(document: BoardDocument(path: "Boards/Test.canvas", name: "Test", revision: "r\(revision)", nodes: nodes, edges: edges))
    }

    func echoLastCommit() {
        guard let last = recorder.commits.last else { return }
        load(nodes: last.nodes, edges: last.edges)
    }

    func event(_ type: NSEvent.EventType, at point: CGPoint, clicks: Int = 1, modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.mouseEvent(
            with: type,
            location: view.convert(point, to: nil),
            modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: clicks,
            pressure: 1
        )!
    }

    func drag(from start: CGPoint, to end: CGPoint, modifiers: NSEvent.ModifierFlags = []) {
        view.mouseDown(with: event(.leftMouseDown, at: start, modifiers: modifiers))
        let steps = 6
        for step in 1...steps {
            let t = CGFloat(step) / CGFloat(steps)
            let point = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
            view.mouseDragged(with: event(.leftMouseDragged, at: point, modifiers: modifiers))
        }
        view.mouseUp(with: event(.leftMouseUp, at: end, modifiers: modifiers))
    }

    func click(at point: CGPoint, clicks: Int = 1, modifiers: NSEvent.ModifierFlags = []) {
        view.mouseDown(with: event(.leftMouseDown, at: point, clicks: clicks, modifiers: modifiers))
        view.mouseUp(with: event(.leftMouseUp, at: point, clicks: clicks, modifiers: modifiers))
    }

    func hover(at point: CGPoint) {
        view.mouseMoved(with: event(.mouseMoved, at: point))
    }

    func key(_ code: UInt16, characters: String = "", modifiers: NSEvent.ModifierFlags = []) {
        let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: code
        )!
        view.keyDown(with: event)
    }
}

@MainActor
@Suite(.serialized)
struct CanvasInteractionTests {
    let card = BoardCard(id: "object-a", objectType: .idea, title: "Idea", preview: "Preview")

    func harness() -> CanvasHarness {
        CanvasHarness(nodes: [
            CanvasSamples.section("section", x: 0, y: 0, width: 400, height: 400),
            CanvasSamples.node("a", kind: .object, x: 40, y: 40, width: 300, height: 130, file: "Ideas/Idea.md", objectId: "object-a", card: card),
            CanvasSamples.node("b", x: 600, y: 40, width: 260, height: 120, text: "Second"),
        ])
    }

    @Test
    func draggingACardMovesItOnTheGridAndCommitsOnce() {
        let canvas = harness()
        canvas.drag(from: CGPoint(x: 200, y: 100), to: CGPoint(x: 225, y: 251))
        #expect(canvas.recorder.commits.count == 1)
        let moved = canvas.recorder.commits[0].node(withId: "a")
        #expect(moved?.x == 64)
        #expect(moved?.y == 192)
        #expect(moved?.file == "Ideas/Idea.md")
        #expect(moved?.objectId == "object-a")
        #expect(canvas.undoManager.undoActionName == CanvasStrings.Undo.move)
        canvas.undoManager.undo()
        #expect(canvas.content.node(withId: "a")?.x == 40)
        #expect(canvas.recorder.commits.count == 2)
    }

    @Test
    func draggingASectionCarriesItsCards() {
        let canvas = harness()
        canvas.drag(from: CGPoint(x: 200, y: 300), to: CGPoint(x: 280, y: 380))
        let commit = canvas.recorder.commits.last
        #expect(commit?.node(withId: "section")?.x == 80)
        #expect(commit?.node(withId: "a")?.x == 120)
        #expect(commit?.node(withId: "a")?.y == 120)
        #expect(commit?.node(withId: "b")?.x == 600)
    }

    @Test
    func resizingFromTheCornerSnapsAndCommits() {
        let canvas = harness()
        canvas.drag(from: CGPoint(x: 860, y: 160), to: CGPoint(x: 921, y: 203))
        let resized = canvas.recorder.commits.last?.node(withId: "b")
        #expect(resized?.width == 320)
        #expect(resized?.height == 160)
        #expect(canvas.undoManager.undoActionName == CanvasStrings.Undo.resize)
    }

    @Test
    func draggingFromAHandleCreatesAnArrowWithSides() {
        let canvas = harness()
        canvas.hover(at: CGPoint(x: 200, y: 100))
        let handle = CanvasHitTesting.connectorCenter(for: .right, on: CGRect(x: 40, y: 40, width: 300, height: 130), scale: 1)
        canvas.drag(from: handle, to: CGPoint(x: 700, y: 100))
        let edges = canvas.recorder.commits.last?.edges ?? []
        #expect(edges.count == 1)
        #expect(edges.first?.fromNode == "a")
        #expect(edges.first?.toNode == "b")
        #expect(edges.first?.fromSide == "right")
        #expect(edges.first?.toSide == "left")
        #expect(canvas.view.selection.edgeIds == Set(edges.map(\.id)))
    }

    @Test
    func rubberBandSelectsCardsAndDeleteRemovesThemWithTheirArrows() {
        let canvas = CanvasHarness(
            nodes: [
                CanvasSamples.node("a", x: 40, y: 500),
                CanvasSamples.node("b", x: 300, y: 500),
                CanvasSamples.node("c", x: 600, y: 500),
            ],
            edges: [CanvasSamples.edge("ab", from: "a", to: "b"), CanvasSamples.edge("bc", from: "b", to: "c")]
        )
        canvas.drag(from: CGPoint(x: 20, y: 480), to: CGPoint(x: 420, y: 600))
        #expect(canvas.view.selection.nodeIds == ["a", "b"])
        #expect(canvas.recorder.commits.isEmpty)
        canvas.key(51)
        let commit = canvas.recorder.commits.last
        #expect(commit?.nodes.map(\.id) == ["c"])
        #expect(commit?.edges.isEmpty == true)
        canvas.undoManager.undo()
        #expect(canvas.content.nodes.count == 3)
        #expect(canvas.content.edges.count == 2)
        canvas.undoManager.redo()
        #expect(canvas.content.nodes.count == 1)
    }

    @Test
    func shiftClickExtendsAndCommandASelectsAll() {
        let canvas = harness()
        canvas.click(at: CGPoint(x: 200, y: 100))
        canvas.click(at: CGPoint(x: 700, y: 100), modifiers: .shift)
        #expect(canvas.view.selection.nodeIds == ["a", "b"])
        canvas.key(0, characters: "a", modifiers: .command)
        #expect(canvas.view.selection.nodeIds == ["a", "b", "section"])
    }

    @Test
    func doubleClickOnEmptyCanvasCreatesANoteAfterTyping() throws {
        let canvas = harness()
        canvas.click(at: CGPoint(x: 700, y: 500), clicks: 2)
        let editor = try #require(canvas.view.inlineEditor)
        #expect(canvas.recorder.commits.isEmpty)
        editor.textView.insertText("Fresh thought", replacementRange: NSRange(location: 0, length: 0))
        canvas.view.finishEditing(commit: true)
        let commit = try #require(canvas.recorder.commits.last)
        let note = try #require(commit.nodes.first { $0.text == "Fresh thought" })
        #expect(note.kind == .text)
        #expect(note.width == 260)
        #expect(canvas.undoManager.undoActionName == CanvasStrings.Undo.addNote)
        canvas.undoManager.undo()
        #expect(canvas.content.nodes.count == 3)
    }

    @Test
    func abandoningAnEmptyNewNoteLeavesNoTrace() {
        let canvas = harness()
        canvas.click(at: CGPoint(x: 700, y: 500), clicks: 2)
        #expect(canvas.view.inlineEditor != nil)
        canvas.view.finishEditing(commit: true)
        #expect(canvas.recorder.commits.isEmpty)
        #expect(canvas.view.scene.nodes.count == 3)
        #expect(!canvas.undoManager.canUndo)
    }

    @Test
    func editingAnExistingNoteCommitsTheNewText() throws {
        let canvas = harness()
        canvas.click(at: CGPoint(x: 700, y: 100), clicks: 2)
        let editor = try #require(canvas.view.inlineEditor)
        editor.textView.string = "Second, revised"
        canvas.view.finishEditing(commit: true)
        #expect(canvas.recorder.commits.last?.node(withId: "b")?.text == "Second, revised")
        #expect(canvas.undoManager.undoActionName == CanvasStrings.Undo.editNote)
    }

    @Test
    func doubleClickOnAnObjectOpensIt() {
        let canvas = harness()
        canvas.click(at: CGPoint(x: 200, y: 100), clicks: 2)
        #expect(canvas.openedObjects == ["object-a"])
    }

    @Test
    func arrowKeysNudgeIntoOneUndoStep() {
        let canvas = harness()
        canvas.click(at: CGPoint(x: 700, y: 100))
        canvas.key(124)
        canvas.key(124)
        canvas.key(125, modifiers: .shift)
        canvas.view.flushNudge()
        let moved = canvas.recorder.commits.last?.node(withId: "b")
        #expect(canvas.recorder.commits.count == 1)
        #expect(moved?.x == 602)
        #expect(moved?.y == 50)
        #expect(canvas.undoManager.undoActionName == CanvasStrings.Undo.nudge)
    }

    @Test
    func echoKeepsSelectionAndUndoWhileExternalChangeClearsUndo() {
        let canvas = harness()
        canvas.drag(from: CGPoint(x: 700, y: 100), to: CGPoint(x: 740, y: 100))
        canvas.click(at: CGPoint(x: 200, y: 100))
        let viewport = canvas.view.viewport
        canvas.echoLastCommit()
        #expect(canvas.view.selection.nodeIds == ["a"])
        #expect(canvas.undoManager.canUndo)
        #expect(canvas.view.viewport == viewport)

        var external = canvas.content
        external.nodes.append(CanvasSamples.node("claude", x: 100, y: 600, text: "From Claude"))
        canvas.load(nodes: external.nodes, edges: external.edges)
        #expect(canvas.view.scene.node("claude") != nil)
        #expect(canvas.view.selection.nodeIds == ["a"])
        #expect(!canvas.undoManager.canUndo)
        #expect(canvas.view.viewport == viewport)
        #expect(canvas.recorder.commits.count == 1)
    }

    @Test
    func droppingAnObjectCreatesACardOrRevealsTheExistingOne() {
        let canvas = harness()
        let fresh = ObjectDragPayload(id: "object-new", path: "Papers/New.md", title: "New paper", objectType: .paper, preview: "Abstract")
        canvas.view.dropObjects([fresh], at: CGPoint(x: 700, y: 500))
        let created = canvas.recorder.commits.last?.nodes.first { $0.objectId == "object-new" }
        #expect(created?.file == "Papers/New.md")
        #expect(created?.card?.title == "New paper")
        #expect(canvas.undoManager.undoActionName == CanvasStrings.Undo.addObject)

        let commits = canvas.recorder.commits.count
        let existing = ObjectDragPayload(id: "object-a", path: "Ideas/Idea.md", title: "Idea", objectType: .idea, preview: "")
        canvas.view.dropObjects([existing], at: CGPoint(x: 900, y: 600))
        #expect(canvas.recorder.commits.count == commits)
        #expect(canvas.view.selection.nodeIds == ["a"])
    }

    @Test
    func copyAndPasteDuplicatesWithNewIds() throws {
        let canvas = harness()
        canvas.click(at: CGPoint(x: 700, y: 100))
        canvas.view.duplicate(nil)
        let commit = try #require(canvas.recorder.commits.last)
        #expect(commit.nodes.count == 4)
        let copy = try #require(commit.nodes.last)
        #expect(copy.id != "b")
        #expect(copy.text == "Second")
        #expect(canvas.view.selection.nodeIds == [copy.id])
        #expect(canvas.undoManager.undoActionName == CanvasStrings.Undo.duplicate)
    }

    @Test
    func contextMenuOffersActionsForTheClickedItem() throws {
        let canvas = harness()
        let menu = try #require(canvas.view.menu(for: canvas.event(.rightMouseDown, at: CGPoint(x: 700, y: 100))))
        let titles = menu.items.map(\.title)
        #expect(titles.contains(CanvasStrings.Menu.editText))
        #expect(titles.contains(CanvasStrings.Menu.delete))
        #expect(canvas.view.selection.nodeIds == ["b"])
        let empty = try #require(canvas.view.menu(for: canvas.event(.rightMouseDown, at: CGPoint(x: 900, y: 650))))
        #expect(empty.items.map(\.title).contains(CanvasStrings.Menu.addNote))
    }

    @Test
    func visibleItemsAreExposedToAccessibility() throws {
        let canvas = harness()
        let children = try #require(canvas.view.accessibilityChildren() as? [NSAccessibilityElement])
        let labels = children.compactMap { $0.accessibilityLabel() }
        #expect(labels.contains(CanvasStrings.Accessibility.note("Second")))
        #expect(labels.contains(CanvasStrings.Accessibility.section("section")))
        #expect(children.contains { $0.accessibilityRole() == .button })
        #expect(canvas.view.accessibilityRole() == .group)
    }

    @Test
    func externalChangeDuringADragKeepsTheDrag() {
        let canvas = harness()
        canvas.view.mouseDown(with: canvas.event(.leftMouseDown, at: CGPoint(x: 700, y: 100)))
        canvas.view.mouseDragged(with: canvas.event(.leftMouseDragged, at: CGPoint(x: 720, y: 100)))
        var external = canvas.content
        external.nodes.append(CanvasSamples.node("claude", x: 100, y: 600, text: "From Claude"))
        canvas.load(nodes: external.nodes, edges: external.edges)
        canvas.view.mouseDragged(with: canvas.event(.leftMouseDragged, at: CGPoint(x: 740, y: 100)))
        canvas.view.mouseUp(with: canvas.event(.leftMouseUp, at: CGPoint(x: 740, y: 100)))
        let commit = canvas.recorder.commits.last
        #expect(commit?.node(withId: "b")?.x == 640)
        #expect(commit?.node(withId: "claude") != nil)
    }

    @Test
    func hostedCanvasRegistersUndoWithTheWindowsUndoManager() throws {
        let document = BoardDocument(path: "Boards/Hosted.canvas", name: "Hosted", revision: "r1", nodes: [CanvasSamples.node("a", x: 40, y: 40, text: "A")], edges: [])
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: BoardCanvas(document: document, onCommit: { _, _ in }, onOpenObject: { _ in }))
        host.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        func find(_ view: NSView) -> BoardCanvasView? {
            if let canvas = view as? BoardCanvasView {
                return canvas
            }
            return view.subviews.lazy.compactMap(find).first
        }
        let canvas = try #require(find(host))
        let windowManager = try #require(window.undoManager)
        #expect(canvas.undoManager === windowManager)
        windowManager.groupsByEvent = false
        canvas.selection = CanvasSelection(nodeIds: ["a"])
        canvas.deleteSelection()
        #expect(windowManager.canUndo)
        #expect(windowManager.undoActionName == CanvasStrings.Undo.delete)
        window.contentView = nil
    }

    @Test
    func zoomKeepsThePointUnderThePointer() {
        let canvas = harness()
        let anchor = CGPoint(x: 300, y: 200)
        let before = canvas.view.viewport.worldPoint(anchor)
        canvas.view.setViewport(canvas.view.viewport.zoomed(to: 2, anchoredAt: anchor))
        let after = canvas.view.viewport.worldPoint(anchor)
        #expect(abs(before.x - after.x) < 0.001)
        #expect(canvas.view.viewport.scale == 2)
    }
}
