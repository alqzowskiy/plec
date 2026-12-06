import AppKit
import Carbon.HIToolbox
import Foundation
import Testing

@testable import Plura

@Suite
struct CapturePlacementTests {
    private let screen = CGRect(x: 0, y: 0, width: 1920, height: 1055)

    @Test
    func thePanelIsCenteredNearTheTop() {
        let size = CGSize(width: CapturePlacement.width, height: 96)
        let frame = CapturePlacement.frame(size: size, in: screen)
        #expect(frame.midX == screen.midX)
        #expect(frame.size == size)
        #expect(frame.maxY < screen.maxY)
        #expect(frame.maxY > screen.maxY - screen.height * 0.3)
        #expect(screen.contains(frame))
    }

    @Test
    func theTopGapIsClampedOnTinyAndHugeScreens() {
        let size = CGSize(width: 580, height: 90)
        let tiny = CGRect(x: 0, y: 0, width: 800, height: 300)
        #expect(tiny.maxY - CapturePlacement.frame(size: size, in: tiny).maxY == 60)
        let huge = CGRect(x: 0, y: 0, width: 5120, height: 2800)
        #expect(huge.maxY - CapturePlacement.frame(size: size, in: huge).maxY == 220)
    }

    @Test
    func aSecondScreenWithAnOffsetIsRespected() {
        let second = CGRect(x: 1920, y: -200, width: 1440, height: 900)
        let frame = CapturePlacement.frame(size: CGSize(width: 580, height: 100), in: second)
        #expect(frame.midX == second.midX)
        #expect(second.contains(frame))
    }

    @Test
    func growingKeepsTheTopEdgeInPlace() {
        let start = CapturePlacement.frame(size: CGSize(width: 580, height: 96), in: screen)
        let grown = CapturePlacement.resized(start, to: CGSize(width: 580, height: 220))
        #expect(grown.maxY == start.maxY)
        #expect(grown.midX == start.midX)
        #expect(grown.height == 220)
        let shrunk = CapturePlacement.resized(grown, to: CGSize(width: 580, height: 96))
        #expect(shrunk == start)
    }

    @Test
    func theScreenWithTheMouseIsChosen() {
        let frames = [
            CGRect(x: 0, y: 0, width: 1920, height: 1080),
            CGRect(x: 1920, y: 0, width: 1920, height: 1080),
        ]
        #expect(CapturePlacement.screenIndex(containing: CGPoint(x: 100, y: 100), in: frames) == 0)
        #expect(CapturePlacement.screenIndex(containing: CGPoint(x: 2500, y: 900), in: frames) == 1)
        #expect(CapturePlacement.screenIndex(containing: CGPoint(x: 5000, y: 100), in: frames) == nil)
        #expect(CapturePlacement.screenIndex(containing: CGPoint(x: 100, y: 100), in: []) == nil)
    }
}

@Suite
struct CaptureScreenChoiceTests {
    private let frames = [
        CGRect(x: 0, y: 0, width: 1470, height: 956),
        CGRect(x: 863, y: 956, width: 1920, height: 1080),
    ]

    @Test
    func underTestsThePanelGoesToTheSecondDisplayWhateverTheMouseDoes() {
        let onMain = CGPoint(x: 100, y: 100)
        #expect(CapturePlacement.targetIndex(mouse: onMain, frames: frames, underTests: true) == 1)
        #expect(CapturePlacement.targetIndex(mouse: CGPoint(x: 1000, y: 1500), frames: frames, underTests: true) == 1)
    }

    @Test
    func underTestsASingleDisplayMeansNoPanelAtAll() {
        #expect(CapturePlacement.targetIndex(mouse: .zero, frames: [frames[0]], underTests: true) == nil)
        #expect(CapturePlacement.targetIndex(mouse: .zero, frames: [], underTests: true) == nil)
    }

    @Test
    func inTheRealAppThePanelFollowsTheMouse() {
        #expect(CapturePlacement.targetIndex(mouse: CGPoint(x: 100, y: 100), frames: frames, underTests: false) == 0)
        #expect(CapturePlacement.targetIndex(mouse: CGPoint(x: 1000, y: 1500), frames: frames, underTests: false) == 1)
        #expect(CapturePlacement.targetIndex(mouse: CGPoint(x: -500, y: -500), frames: frames, underTests: false) == 0)
        #expect(CapturePlacement.targetIndex(mouse: .zero, frames: [], underTests: false) == nil)
    }
}

@Suite
struct CapturePanelBehaviourTests {
    @Test
    func thePanelTakesKeyInputWithoutActivatingTheApp() {
        let panel = CapturePanel()
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(panel.styleMask.contains(.borderless))
        #expect(panel.canBecomeKey)
        #expect(!panel.canBecomeMain)
        #expect(panel.isFloatingPanel)
        #expect(panel.level == .floating)
        #expect(!panel.hidesOnDeactivate)
        #expect(!panel.isReleasedWhenClosed)
        #expect(!panel.isOpaque)
        #expect(panel.collectionBehavior.contains(.canJoinAllSpaces))
        #expect(panel.collectionBehavior.contains(.fullScreenAuxiliary))
        #expect(!panel.isVisible)
    }

    @Test
    func losingKeyAndEscapeAreForwarded() {
        let panel = CapturePanel()
        var resigned = 0
        var cancelled = 0
        panel.onResignKey = {
            resigned += 1
        }
        panel.onCancel = {
            cancelled += 1
        }
        panel.resignKey()
        panel.cancelOperation(nil)
        #expect(resigned == 1)
        #expect(cancelled == 1)
    }
}

@Suite
struct CaptureTextViewTests {
    private func event(_ keyCode: Int, _ modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "\r",
                charactersIgnoringModifiers: "\r",
                isARepeat: false,
                keyCode: UInt16(keyCode)
            )
        )
    }

    private func makeTextView() -> CaptureTextView {
        CaptureTextView.makeScrollView().1
    }

    @Test
    func returnSavesAndLeavesTheTextAlone() throws {
        let textView = makeTextView()
        textView.string = "A thought"
        var submitted = 0
        textView.onSubmit = {
            submitted += 1
        }
        textView.keyDown(with: try event(kVK_Return))
        textView.keyDown(with: try event(kVK_ANSI_KeypadEnter))
        textView.keyDown(with: try event(kVK_Return, .command))
        #expect(submitted == 3)
        #expect(textView.string == "A thought")
    }

    @Test
    func shiftReturnAndOptionReturnInsertANewLine() throws {
        let textView = makeTextView()
        var submitted = 0
        textView.onSubmit = {
            submitted += 1
        }
        textView.keyDown(with: try event(kVK_Return, .shift))
        textView.keyDown(with: try event(kVK_Return, .option))
        #expect(submitted == 0)
        #expect(textView.string == "\n\n")
    }

    @Test
    func escapeCancels() {
        let textView = makeTextView()
        var cancelled = 0
        textView.onCancel = {
            cancelled += 1
        }
        textView.cancelOperation(nil)
        #expect(cancelled == 1)
    }

    @Test
    func aReadOnlyFieldDoesNotSubmit() throws {
        let textView = makeTextView()
        textView.isEditable = false
        var submitted = 0
        textView.onSubmit = {
            submitted += 1
        }
        textView.keyDown(with: try event(kVK_Return))
        #expect(submitted == 0)
    }

    @Test
    func theFieldGrowsWithTheTextAndStopsAtSixLines() {
        let textView = makeTextView()
        let width: CGFloat = 540
        let empty = textView.fittingHeight(forWidth: width)
        textView.string = "one"
        let one = textView.fittingHeight(forWidth: width)
        textView.string = "one\ntwo\nthree"
        let three = textView.fittingHeight(forWidth: width)
        textView.string = (1...6).map { "line \($0)" }.joined(separator: "\n")
        let six = textView.fittingHeight(forWidth: width)
        textView.string = (1...40).map { "line \($0)" }.joined(separator: "\n")
        let many = textView.fittingHeight(forWidth: width)
        #expect(empty == one)
        #expect(one > 0)
        #expect(three > one)
        #expect(six > three)
        #expect(many == six)
        #expect(abs(six - one * 6) <= 6)
    }

    @Test
    func aTrailingNewLineAddsAnEmptyLine() {
        let textView = makeTextView()
        textView.string = "one"
        let one = textView.fittingHeight(forWidth: 540)
        textView.string = "one\n"
        let two = textView.fittingHeight(forWidth: 540)
        #expect(two > one)
    }

    @Test
    func longTextWrapsInsteadOfGrowingSideways() {
        let textView = makeTextView()
        textView.string = String(repeating: "wrapping words ", count: 8)
        let narrow = textView.fittingHeight(forWidth: 400)
        let wide = textView.fittingHeight(forWidth: 2000)
        #expect(narrow > wide)
    }

    @Test
    func pastedTextStaysPlain() {
        let textView = makeTextView()
        #expect(!textView.isRichText)
        #expect(!textView.importsGraphics)
        #expect(!textView.isAutomaticDashSubstitutionEnabled)
        #expect(!textView.isAutomaticQuoteSubstitutionEnabled)
    }
}
