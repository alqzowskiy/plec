import AppKit
import CoreGraphics
import Foundation
import PluraCore
import Testing

@testable import Plura

@Suite
struct CanvasEditorTests {
    let card = BoardCard(id: "object-1", objectType: .paper, title: "Survey", preview: "A survey")

    func sampleContent() -> BoardContent {
        BoardContent(
            nodes: [
                CanvasSamples.section("section", x: 0, y: 0, width: 400, height: 400),
                CanvasSamples.node("a", x: 40, y: 40, text: "First"),
                CanvasSamples.node("b", kind: .object, x: 600, y: 40, width: 300, height: 130, file: "Papers/Survey.md", objectId: "object-1", card: card),
            ],
            edges: [CanvasSamples.edge("e", from: "a", to: "b", fromSide: "right", toSide: "left")]
        )
    }

    func makeEditor(undoManager: UndoManager, recorder: CommitRecorder) -> BoardEditor {
        BoardEditor(
            content: sampleContent(),
            undoManagerProvider: { undoManager },
            commitHandler: { recorder.record($0, $1) }
        )
    }

    @Test
    func performCommitsTheCompleteListsAndRegistersAnUndo() {
        let undoManager = makeTestUndoManager()
        let recorder = CommitRecorder()
        let editor = makeEditor(undoManager: undoManager, recorder: recorder)
        let changed = editor.perform("Move") { $0.translateNodes(["a"], by: CGVector(dx: 16, dy: 8)) }
        #expect(changed)
        #expect(recorder.commits.count == 1)
        #expect(recorder.commits[0].nodes.count == 3)
        #expect(recorder.commits[0].edges.count == 1)
        #expect(editor.content.node(withId: "a")?.x == 56)
        #expect(undoManager.canUndo)
        #expect(undoManager.undoActionName == "Move")
    }

    @Test
    func noOpChangesAreNotCommitted() {
        let undoManager = makeTestUndoManager()
        let recorder = CommitRecorder()
        let editor = makeEditor(undoManager: undoManager, recorder: recorder)
        let changed = editor.perform("Move") { $0.translateNodes(["a"], by: .zero) }
        #expect(!changed)
        #expect(recorder.commits.isEmpty)
        #expect(!undoManager.canUndo)
    }

    @Test
    func undoAndRedoRestoreContentSelectionAndCommitEachTime() {
        let undoManager = makeTestUndoManager()
        let recorder = CommitRecorder()
        let editor = makeEditor(undoManager: undoManager, recorder: recorder)
        editor.selection = CanvasSelection(nodeIds: ["a"])
        editor.perform("Delete", selecting: .empty) { $0.remove(CanvasSelection(nodeIds: ["a"])) }
        #expect(editor.content.node(withId: "a") == nil)
        #expect(editor.content.edges.isEmpty)
        #expect(editor.selection.isEmpty)

        undoManager.undo()
        #expect(editor.content == sampleContent())
        #expect(editor.selection.nodeIds == ["a"])
        #expect(recorder.commits.count == 2)
        #expect(undoManager.canRedo)
        #expect(undoManager.redoActionName == "Delete")

        undoManager.redo()
        #expect(editor.content.node(withId: "a") == nil)
        #expect(recorder.commits.count == 3)
        undoManager.undo()
        #expect(editor.content == sampleContent())
    }

    @Test
    func echoOfOwnCommitChangesNothing() {
        let undoManager = makeTestUndoManager()
        let recorder = CommitRecorder()
        let editor = makeEditor(undoManager: undoManager, recorder: recorder)
        editor.perform("Move") { $0.translateNodes(["a"], by: CGVector(dx: 8, dy: 0)) }
        editor.selection = CanvasSelection(nodeIds: ["a"])
        let echo = recorder.commits[0]
        #expect(editor.receive(echo) == .unchanged)
        #expect(undoManager.canUndo)
        #expect(editor.selection.nodeIds == ["a"])
        #expect(!editor.hasPendingCommits)
    }

    @Test
    func staleEchoOfAnEarlierCommitIsIgnored() {
        let undoManager = makeTestUndoManager()
        let recorder = CommitRecorder()
        let editor = makeEditor(undoManager: undoManager, recorder: recorder)
        editor.perform("Move") { $0.translateNodes(["a"], by: CGVector(dx: 8, dy: 0)) }
        editor.perform("Move") { $0.translateNodes(["b"], by: CGVector(dx: 8, dy: 0)) }
        let latest = editor.content
        #expect(editor.receive(recorder.commits[0]) == .staleEcho)
        #expect(editor.content == latest)
        #expect(undoManager.canUndo)
        #expect(editor.receive(recorder.commits[1]) == .unchanged)
    }

    @Test
    func echoWithFresherCardsUpdatesCardsButKeepsUndo() {
        let undoManager = makeTestUndoManager()
        let recorder = CommitRecorder()
        let editor = makeEditor(undoManager: undoManager, recorder: recorder)
        editor.perform("Move") { $0.translateNodes(["a"], by: CGVector(dx: 8, dy: 0)) }
        var echo = recorder.commits[0]
        echo.updateNode("b") { $0.card?.title = "Survey, revised" }
        #expect(editor.receive(echo) == .cardsRefreshed)
        #expect(editor.content.node(withId: "b")?.card?.title == "Survey, revised")
        #expect(undoManager.canUndo)
        undoManager.undo()
        #expect(editor.content.node(withId: "b")?.card?.title == "Survey, revised")
        #expect(editor.content.node(withId: "a")?.x == 40)
    }

    @Test
    func externalChangeIsAppliedKeepsSurvivingSelectionAndClearsUndo() {
        let undoManager = makeTestUndoManager()
        let recorder = CommitRecorder()
        let editor = makeEditor(undoManager: undoManager, recorder: recorder)
        editor.perform("Move") { $0.translateNodes(["a"], by: CGVector(dx: 8, dy: 0)) }
        editor.selection = CanvasSelection(nodeIds: ["a", "b"], edgeIds: ["e"])
        var external = editor.content
        external.removeNodes(["b"])
        external.nodes.append(CanvasSamples.node("claude-1", x: 900, y: 900, text: "Added by Claude"))
        let outcome = editor.receive(external)
        #expect(outcome == .external(inserted: ["claude-1"], removed: ["b"]))
        #expect(editor.content == external)
        #expect(editor.selection == CanvasSelection(nodeIds: ["a"]))
        #expect(!undoManager.canUndo)
        #expect(recorder.commits.count == 1)
    }

    @Test
    func resetReplacesEverything() {
        let undoManager = makeTestUndoManager()
        let recorder = CommitRecorder()
        let editor = makeEditor(undoManager: undoManager, recorder: recorder)
        editor.perform("Move") { $0.translateNodes(["a"], by: CGVector(dx: 8, dy: 0)) }
        editor.selection = CanvasSelection(nodeIds: ["a"])
        editor.reset(to: BoardContent())
        #expect(editor.content.isEmpty)
        #expect(editor.selection.isEmpty)
        #expect(!undoManager.canUndo)
    }

    @Test
    func everyMutationIsUndoable() {
        let undoManager = makeTestUndoManager()
        let recorder = CommitRecorder()
        let editor = makeEditor(undoManager: undoManager, recorder: recorder)
        let factory = CanvasSamples.factory()
        let original = editor.content
        let actions: [(String, (inout BoardContent) -> Void)] = [
            ("Move", { $0.translateNodes(["a", "b"], by: CGVector(dx: 24, dy: -8)) }),
            ("Resize", { $0.setFrames(["section": CGRect(x: 0, y: 0, width: 520, height: 480)]) }),
            ("Add Note", { $0.nodes.append(factory.note(centeredAt: CGPoint(x: 100, y: 600), text: "Note")) }),
            ("Add Section", { $0.insertSection(factory.section(centeredAt: CGPoint(x: -600, y: 0), label: "Later")) }),
            ("Add Arrow", { $0.edges.append(factory.edge(from: "b", side: .left, to: "a", side: .right)) }),
            ("Edit Note", { $0.updateNode("a") { $0.text = "Changed" } }),
            ("Rename Section", { $0.updateNode("section") { $0.label = "Renamed" } }),
            ("Edit Arrow Label", { $0.updateEdge("e") { $0.label = "supports" } }),
            ("Change Color", { $0.setColor("4", nodes: ["a"], edges: ["e"]) }),
            ("Reverse Arrow", { $0.reverseEdge("e") }),
            ("Delete", { $0.remove(CanvasSelection(nodeIds: ["b"])) }),
        ]
        var states = [original]
        for (name, action) in actions {
            #expect(editor.perform(name, action))
            states.append(editor.content)
        }
        for expected in states.dropLast().reversed() {
            undoManager.undo()
            #expect(editor.content == expected)
        }
        #expect(editor.content == original)
        for expected in states.dropFirst() {
            undoManager.redo()
            #expect(editor.content == expected)
        }
    }
}

@Suite
struct BoardMutationTests {
    @Test
    func removingANodeRemovesItsArrows() {
        var content = BoardContent(
            nodes: [CanvasSamples.node("a"), CanvasSamples.node("b"), CanvasSamples.node("c")],
            edges: [
                CanvasSamples.edge("ab", from: "a", to: "b"),
                CanvasSamples.edge("bc", from: "b", to: "c"),
                CanvasSamples.edge("ca", from: "c", to: "a"),
            ]
        )
        content.removeNodes(["b"])
        #expect(content.nodes.map(\.id) == ["a", "c"])
        #expect(content.edges.map(\.id) == ["ca"])
    }

    @Test
    func untouchedFieldsSurviveMutations() {
        var object = CanvasSamples.node("o", kind: .object, x: 0, y: 0, file: "Papers/A.md", objectId: "id-a")
        object.color = "#AABBCC"
        object.stage = "diagnose"
        object.url = "https://example.org"
        var content = BoardContent(nodes: [object], edges: [])
        content.translateNodes(["o"], by: CGVector(dx: 10, dy: 20))
        content.setFrames(["o": CGRect(x: 10, y: 20, width: 320, height: 140)])
        let moved = content.nodes[0]
        #expect(moved.file == "Papers/A.md")
        #expect(moved.objectId == "id-a")
        #expect(moved.color == "#AABBCC")
        #expect(moved.stage == "diagnose")
        #expect(moved.url == "https://example.org")
        #expect(moved.frame == CGRect(x: 10, y: 20, width: 320, height: 140))
    }

    @Test
    func framesAreStoredAsRoundedIntegers() {
        var node = CanvasSamples.node("n")
        node.frame = CGRect(x: 10.4, y: -3.6, width: 99.5, height: 60.2)
        #expect(node.x == 10)
        #expect(node.y == -4)
        #expect(node.width == 100)
        #expect(node.height == 60)
    }

    @Test
    func bringToFrontMovesCardsButNotSections() {
        var content = BoardContent(nodes: [
            CanvasSamples.section("s", x: 0, y: 0, width: 400, height: 400),
            CanvasSamples.node("a"),
            CanvasSamples.node("b"),
        ])
        content.bringToFront(["a", "s"])
        #expect(content.nodes.map(\.id) == ["s", "b", "a"])
    }

    @Test
    func reversingAnArrowSwapsEndsAndSides() {
        var content = BoardContent(
            nodes: [CanvasSamples.node("a"), CanvasSamples.node("b")],
            edges: [CanvasSamples.edge("e", from: "a", to: "b", fromSide: "right", toSide: "left")]
        )
        content.reverseEdge("e")
        #expect(content.edges[0].fromNode == "b")
        #expect(content.edges[0].toNode == "a")
        #expect(content.edges[0].fromSide == "left")
        #expect(content.edges[0].toSide == "right")
    }

    @Test
    func sidesAreRefreshedOnlyWhenTheyFaceAway() {
        var content = BoardContent(
            nodes: [CanvasSamples.node("a", x: 0, y: 0), CanvasSamples.node("b", x: 300, y: 0)],
            edges: [
                CanvasSamples.edge("kept", from: "a", to: "b", fromSide: "right", toSide: "left"),
                CanvasSamples.edge("auto", from: "a", to: "b"),
            ]
        )
        content.refreshEdgeSides(touching: ["b"])
        #expect(content.edges[0].fromSide == "right")
        content.translateNodes(["b"], by: CGVector(dx: -700, dy: 0))
        content.refreshEdgeSides(touching: ["b"])
        #expect(content.edges[0].fromSide == "left")
        #expect(content.edges[0].toSide == "right")
        #expect(content.edges[1].fromSide == nil)
    }

    @Test
    func newObjectCardRendersFromThePayload() {
        let factory = CanvasSamples.factory()
        let payload = ObjectDragPayload(id: "obj", path: "Ideas/Main.md", title: "Main", objectType: .idea, preview: "Preview")
        let node = factory.objectCard(for: payload, centeredAt: CGPoint(x: 400, y: 300))
        #expect(node.kind == .object)
        #expect(node.file == "Ideas/Main.md")
        #expect(node.objectId == "obj")
        #expect(node.card == BoardCard(id: "obj", objectType: .idea, title: "Main", preview: "Preview"))
        #expect(node.width == 300)
        #expect(node.height == 130)
        #expect(Int(node.x) % 8 == 0)
        #expect(abs(node.center.x - 400) <= 8)
    }

    @Test
    func existingObjectIsFoundByIdOrPath() {
        let content = BoardContent(nodes: [
            CanvasSamples.node("card", kind: .object, file: "Papers/A.md", objectId: "id-a"),
        ])
        #expect(content.existingObjectNode(objectId: "id-a", path: "Elsewhere.md")?.id == "card")
        #expect(content.existingObjectNode(objectId: "other", path: "Papers/A.md")?.id == "card")
        #expect(content.existingObjectNode(objectId: "other", path: "Other.md") == nil)
    }

    @Test
    func sectionAroundCardsKeepsThePaddingAndSitsOnTheGrid() {
        let factory = CanvasSamples.factory()
        let frame = factory.sectionFrame(enclosing: [
            CGRect(x: 100, y: 100, width: 100, height: 60),
            CGRect(x: 300, y: 250, width: 100, height: 60),
        ])
        #expect(frame == CGRect(x: 72, y: 72, width: 352, height: 264))
    }
}

@Suite
struct BoardFragmentTests {
    @Test
    func fragmentKeepsInternalArrowsAndRemapsIds() {
        let card = BoardCard(id: "obj", objectType: .concept, title: "Entropy", preview: "")
        let content = BoardContent(
            nodes: [
                CanvasSamples.node("a", text: "Hello"),
                CanvasSamples.node("b", kind: .object, x: 200, file: "Concepts/Entropy.md", objectId: "obj", card: card),
                CanvasSamples.node("c", x: 400),
            ],
            edges: [
                CanvasSamples.edge("ab", from: "a", to: "b", fromSide: "right", toSide: "left"),
                CanvasSamples.edge("bc", from: "b", to: "c"),
            ]
        )
        let fragment = BoardFragment(content: content, selection: CanvasSelection(nodeIds: ["a", "b"]))
        #expect(fragment.nodes.count == 2)
        #expect(fragment.edges.map(\.id) == ["ab"])
        let pasted = fragment.instantiated(offset: CGVector(dx: 24, dy: 24), makeId: CanvasSamples.sequentialIds())
        #expect(pasted.nodes.map(\.id) == ["new-1", "new-2"])
        #expect(pasted.edges.count == 1)
        #expect(pasted.edges[0].fromNode == "new-1")
        #expect(pasted.edges[0].toNode == "new-2")
        #expect(pasted.edges[0].fromSide == "right")
        #expect(pasted.nodes[1].card == card)
        #expect(pasted.nodes[1].objectId == "obj")
        #expect(pasted.nodes[0].x == 24)
    }

    @Test
    func fragmentSurvivesThePasteboard() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("plura-canvas-tests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let content = BoardContent(nodes: [CanvasSamples.node("a", text: "Hello")], edges: [])
        let fragment = BoardFragment(content: content, selection: CanvasSelection(nodeIds: ["a"]))
        fragment.write(to: pasteboard)
        #expect(BoardFragment.read(from: pasteboard) == fragment)
        #expect(pasteboard.string(forType: .string) == "Hello")
    }

    @Test
    func droppedObjectPayloadIsReadFromItsTransferableRepresentation() async throws {
        let payload = ObjectDragPayload(id: "obj", path: "Papers/A.md", title: "A", objectType: .paper, preview: "Preview")
        let exported = try await payload.exported(as: .pluraObject)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("plura-canvas-drop-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setData(exported, forType: ObjectDropReading.pasteboardType)
        pasteboard.writeObjects([item])
        #expect(ObjectDropReading.offersObjects(pasteboard))
        #expect(ObjectDropReading.payloads(from: pasteboard) == [payload])
    }
}
