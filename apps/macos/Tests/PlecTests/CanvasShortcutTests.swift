import AppKit
import Carbon.HIToolbox
import PlecCore
import Testing

@testable import Plec

@MainActor
@Suite(.serialized)
struct CanvasShortcutTests {
    private func harness() -> CanvasHarness {
        CanvasHarness(nodes: [
            CanvasSamples.node("a", x: 40, y: 40, width: 260, height: 120, text: "First"),
            CanvasSamples.node("b", x: 600, y: 40, width: 260, height: 120, text: "Second"),
        ])
    }

    private func commandKey(_ code: Int, characters: String, in canvas: CanvasHarness) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: .command,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: canvas.window.windowNumber,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: characters,
                isARepeat: false,
                keyCode: UInt16(code)
            )
        )
    }

    private func click(in canvas: CanvasHarness) throws -> NSEvent {
        try #require(
            NSEvent.mouseEvent(
                with: .leftMouseUp,
                location: .zero,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: canvas.window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 0
            )
        )
    }

    @Test
    func commandDeleteRemovesTheSelectedCardsInsteadOfTheBoard() throws {
        let canvas = harness()
        #expect(canvas.window.makeFirstResponder(canvas.view))
        canvas.view.selection = CanvasSelection(nodeIds: ["b"])
        let event = try commandKey(kVK_Delete, characters: "\u{7f}", in: canvas)

        #expect(canvas.view.performKeyEquivalent(with: event))

        #expect(canvas.content.nodeIds == ["a"])
        #expect(canvas.recorder.commits.count == 1)
        #expect(canvas.undoManager.undoActionName == CanvasStrings.Undo.delete)
    }

    @Test
    func commandDeleteOnAnEmptySelectionDoesNothingButIsStillTakenByTheCanvas() throws {
        let canvas = harness()
        #expect(canvas.window.makeFirstResponder(canvas.view))
        let event = try commandKey(kVK_Delete, characters: "\u{7f}", in: canvas)

        #expect(canvas.view.performKeyEquivalent(with: event))
        #expect(BoardCanvasView.handleMenuShortcut(event, in: canvas.window))

        #expect(canvas.content.nodeIds == ["a", "b"])
        #expect(canvas.recorder.commits.isEmpty)
    }

    @Test
    func theMenuItemRoutesTheKeyToAFocusedCanvasButNotAClick() throws {
        let canvas = harness()
        let event = try commandKey(kVK_Delete, characters: "\u{7f}", in: canvas)
        #expect(!BoardCanvasView.handleMenuShortcut(event, in: canvas.window))
        #expect(!canvas.view.performKeyEquivalent(with: event))

        #expect(canvas.window.makeFirstResponder(canvas.view))
        canvas.view.selection = CanvasSelection(nodeIds: ["a"])
        #expect(!BoardCanvasView.handleMenuShortcut(try click(in: canvas), in: canvas.window))
        #expect(!BoardCanvasView.handleMenuShortcut(nil, in: canvas.window))
        #expect(!BoardCanvasView.handleMenuShortcut(try commandKey(kVK_ANSI_1, characters: "1", in: canvas), in: canvas.window))
        #expect(canvas.content.nodeIds == ["a", "b"])

        #expect(BoardCanvasView.handleMenuShortcut(event, in: canvas.window))
        #expect(canvas.content.nodeIds == ["b"])
    }

    @Test
    func commandZeroResetsTheZoomOfAFocusedCanvas() throws {
        let canvas = harness()
        #expect(canvas.window.makeFirstResponder(canvas.view))
        canvas.view.setViewport(CanvasViewport(origin: .zero, scale: 2))
        let event = try commandKey(kVK_ANSI_0, characters: "0", in: canvas)

        #expect(BoardCanvasView.handleMenuShortcut(event, in: canvas.window))

        let target = canvas.view.viewportAnimation?.to.scale ?? canvas.view.viewport.scale
        #expect(abs(target - 1) < 0.001)
        canvas.view.viewportAnimation = nil
        canvas.view.setViewport(CanvasViewport(origin: .zero, scale: 2))
        #expect(canvas.view.performKeyEquivalent(with: event))
        let again = canvas.view.viewportAnimation?.to.scale ?? canvas.view.viewport.scale
        #expect(abs(again - 1) < 0.001)
    }
}
