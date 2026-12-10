import Foundation
import PlecCore
import Testing

@testable import Plec

actor CaptureSaveLog {
    private(set) var intents: [CaptureIntent] = []
    private(set) var destinations: [CaptureDestination] = []

    func record(_ intent: CaptureIntent, _ destination: CaptureDestination) {
        intents.append(intent)
        destinations.append(destination)
    }
}

actor CaptureGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else {
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        for waiter in waiters {
            waiter.resume()
        }
        waiters = []
    }
}

enum CaptureSampleSpaces {
    static let thesis = Space(name: "Thesis", path: "/tmp/plec-sample/Thesis", isCurrent: true, isAvailable: true)
    static let reading = Space(name: "Reading", path: "/tmp/plec-sample/Reading", isCurrent: false, isAvailable: true)
    static let missing = Space(name: "Old", path: "/tmp/plec-sample/Old", isCurrent: false, isAvailable: false)

    static func context(
        phase: AppModel.Phase = .ready,
        spaces: [Space] = [thesis, reading, missing],
        current: String = thesis.path,
        client: VaultClient? = nil
    ) -> CaptureContext {
        CaptureContext(phase: phase, spaces: spaces, currentPath: current, client: client)
    }
}

@Suite
struct CapturePanelModelTests {
    private func model(
        context: CaptureContext = CaptureSampleSpaces.context(),
        log: CaptureSaveLog = CaptureSaveLog(),
        failure: (any Error)? = nil,
        gate: CaptureGate? = nil
    ) -> CapturePanelModel {
        CapturePanelModel(context: { context }) { intent, destination in
            await log.record(intent, destination)
            await gate?.wait()
            if let failure {
                throw failure
            }
            return CaptureResult(id: "x", objectType: .idea, title: "t", isNew: true)
        }
    }

    @Test
    func theCurrentSpaceIsTheDefaultTarget() {
        let panel = model()
        #expect(panel.target == CaptureSampleSpaces.thesis)
        #expect(panel.entries.map(\.space.name) == ["Thesis", "Reading", "Old"])
        #expect(panel.entries.map(\.isChecked) == [true, false, false])
        #expect(panel.entries.map(\.isEnabled) == [true, true, false])
    }

    @Test
    func aChosenSpaceReplacesTheTargetWithoutTouchingTheCurrentOne() {
        let panel = model()
        panel.choose(CaptureSampleSpaces.reading)
        #expect(panel.target == CaptureSampleSpaces.reading)
        #expect(panel.entries.map(\.isChecked) == [false, true, false])
    }

    @Test
    func anUnavailableCurrentSpaceFallsBackToTheFirstAvailableOne() {
        let panel = model(context: CaptureSampleSpaces.context(current: CaptureSampleSpaces.missing.path))
        #expect(panel.target == CaptureSampleSpaces.thesis)
        let other = model(
            context: CaptureSampleSpaces.context(spaces: [CaptureSampleSpaces.missing, CaptureSampleSpaces.reading], current: "")
        )
        #expect(other.target == CaptureSampleSpaces.reading)
    }

    @Test
    func theStatusLineDescribesWhatWillHappen() {
        let panel = model()
        #expect(panel.statusPrefix == CaptureStrings.Panel.saveTo)
        panel.edit("A thought")
        #expect(panel.statusPrefix == CaptureStrings.Panel.idea)
        panel.edit("https://arxiv.org/abs/1706.03762")
        #expect(panel.statusPrefix == CaptureStrings.Panel.paper)
        panel.edit("https://doi.org/10.1038/nature14539")
        #expect(panel.statusPrefix == CaptureStrings.Panel.paperDoi)
        panel.edit("#only-a-tag")
        #expect(panel.intent == nil)
        #expect(panel.statusPrefix == CaptureStrings.Panel.saveTo)
    }

    @Test
    func aSuccessfulSaveClearsTheTextAndAsksTheWindowToClose() async {
        let log = CaptureSaveLog()
        let panel = model(log: log)
        var closed = 0
        panel.onSaved = {
            closed += 1
        }
        panel.edit("Remember this #ml")
        await panel.save()
        #expect(panel.text.isEmpty)
        #expect(panel.failure == nil)
        #expect(!panel.isSaving)
        #expect(closed == 1)
        #expect(await log.intents.count == 1)
        #expect(await log.intents.first?.tags == ["ml", "inbox"])
    }

    @Test
    func aFailureKeepsTheTextAndShowsTheError() async {
        let panel = model(failure: PlecFailure.Network(message: "arXiv is unreachable"))
        var closed = 0
        panel.onSaved = {
            closed += 1
        }
        panel.edit("1706.03762")
        await panel.save()
        #expect(panel.text == "1706.03762")
        #expect(panel.failure == "arXiv is unreachable")
        #expect(!panel.isSaving)
        #expect(closed == 0)
    }

    @Test
    func editingOrChoosingASpaceClearsTheError() async {
        let panel = model(failure: PlecFailure.Network(message: "offline"))
        panel.edit("1706.03762")
        await panel.save()
        #expect(panel.failure != nil)
        panel.edit("1706.03762 ")
        #expect(panel.failure == nil)
        await panel.save()
        #expect(panel.failure != nil)
        panel.choose(CaptureSampleSpaces.reading)
        #expect(panel.failure == nil)
    }

    @Test
    func emptyInputDoesNothing() async {
        let log = CaptureSaveLog()
        let panel = model(log: log)
        var closed = 0
        panel.onSaved = {
            closed += 1
        }
        for input in ["", "   ", "\n", "#tag"] {
            panel.edit(input)
            await panel.save()
        }
        #expect(await log.intents.isEmpty)
        #expect(closed == 0)
        #expect(panel.failure == nil)
    }

    @Test
    func theDestinationUsesTheOpenSpaceClientOnlyForTheCurrentSpace() async throws {
        let space = try CaptureTestSpace.make()
        defer {
            space.remove()
        }
        let current = Space(name: "Open", path: space.path, isCurrent: true, isAvailable: true)
        let context = CaptureSampleSpaces.context(
            spaces: [current, CaptureSampleSpaces.reading],
            current: space.path,
            client: VaultClient(workspace: space.workspace)
        )
        let log = CaptureSaveLog()
        let panel = model(context: context, log: log)
        panel.edit("To the open space")
        await panel.save()
        panel.edit("To another space")
        panel.choose(CaptureSampleSpaces.reading)
        await panel.save()
        let destinations = await log.destinations
        #expect(destinations.count == 2)
        #expect(destinations[0].client != nil)
        #expect(destinations[0].path == space.path)
        #expect(destinations[1].client == nil)
        #expect(destinations[1].path == CaptureSampleSpaces.reading.path)
    }

    @Test
    func theStandardSaverWritesIntoTheOpenSpaceThroughItsClient() async throws {
        let space = try CaptureTestSpace.make()
        defer {
            space.remove()
        }
        let current = Space(name: "Open", path: space.path, isCurrent: true, isAvailable: true)
        let panel = CapturePanelModel(
            context: {
                CaptureSampleSpaces.context(
                    spaces: [current],
                    current: space.path,
                    client: VaultClient(workspace: space.workspace)
                )
            }
        )
        panel.edit("Saved through the real saver #ml")
        await panel.save()
        #expect(panel.failure == nil)
        let page = try CaptureWriter.inbox(in: space.workspace)
        #expect(page.items.map(\.title) == ["Saved through the real saver"])
        #expect(page.items.first?.tags == ["ml", "inbox"])
    }

    @Test
    func theStandardSaverWritesIntoAnotherSpaceWithoutOpeningItInTheApp() async throws {
        let open = try CaptureTestSpace.make()
        let other = try CaptureTestSpace.make()
        defer {
            open.remove()
            other.remove()
        }
        let spaces = [
            Space(name: "Open", path: open.path, isCurrent: true, isAvailable: true),
            Space(name: "Other", path: other.path, isCurrent: false, isAvailable: true),
        ]
        let panel = CapturePanelModel(
            context: {
                CaptureSampleSpaces.context(
                    spaces: spaces,
                    current: open.path,
                    client: VaultClient(workspace: open.workspace)
                )
            }
        )
        panel.choose(spaces[1])
        panel.edit("Goes elsewhere")
        await panel.save()
        #expect(panel.failure == nil)
        try other.workspace.refresh()
        #expect(try CaptureWriter.inbox(in: open.workspace).total == 0)
        #expect(try CaptureWriter.inbox(in: other.workspace).items.map(\.title) == ["Goes elsewhere"])
    }

    @Test
    func theStandardSaverReportsAFolderThatIsGone() async {
        let gone = Space(
            name: "Gone",
            path: FileManager.default.temporaryDirectory.appending(path: "plec-gone-\(UUID().uuidString)").path,
            isCurrent: false,
            isAvailable: true
        )
        let panel = CapturePanelModel(context: {
            CaptureSampleSpaces.context(spaces: [gone], current: "")
        })
        panel.edit("Nowhere to go")
        await panel.save()
        #expect(panel.failure == CaptureStrings.Errors.missingFolder)
        #expect(panel.text == "Nowhere to go")
    }

    @Test
    func discardingKeepsTheDraftWhileASaveIsRunning() async {
        let gate = CaptureGate()
        let panel = model(gate: gate)
        panel.edit("Slow arXiv import 1706.03762")
        let saving = Task {
            await panel.save()
        }
        while !panel.isSaving {
            await Task.yield()
        }
        panel.discard()
        #expect(panel.text == "Slow arXiv import 1706.03762")
        await gate.open()
        await saving.value
        #expect(panel.text.isEmpty)
    }

    @Test
    func discardingClearsAnIdleDraft() {
        let panel = model()
        panel.edit("Draft")
        panel.choose(CaptureSampleSpaces.reading)
        panel.discard()
        #expect(panel.text.isEmpty)
        #expect(panel.target == CaptureSampleSpaces.thesis)
    }

    @Test
    func aDraftKeepsItsChosenSpaceWhenReopenedButAnEmptyOneResets() {
        let panel = model()
        panel.choose(CaptureSampleSpaces.reading)
        panel.edit("Unsent")
        panel.prepareForPresentation()
        #expect(panel.target == CaptureSampleSpaces.reading)
        panel.edit("")
        panel.prepareForPresentation()
        #expect(panel.target == CaptureSampleSpaces.thesis)
    }

    @Test
    func theFirstSpaceMustBeCreatedBeforeCapturing() {
        let none = model(context: CaptureSampleSpaces.context(phase: .needsSpace, spaces: [], current: ""))
        #expect(none.needsSpace)
        let unavailable = model(context: CaptureSampleSpaces.context(spaces: [CaptureSampleSpaces.missing], current: ""))
        #expect(unavailable.needsSpace)
        let needs = model(context: CaptureSampleSpaces.context(phase: .needsSpace))
        #expect(needs.needsSpace)
        #expect(!model().needsSpace)
        #expect(!model(context: CaptureSampleSpaces.context(phase: .loading)).needsSpace)
    }

    @Test
    func savingWithoutAnyTargetReportsIt() async {
        let log = CaptureSaveLog()
        let panel = model(context: CaptureSampleSpaces.context(spaces: [], current: ""), log: log)
        panel.edit("Orphan")
        await panel.save()
        #expect(panel.failure == CaptureStrings.Errors.noSpace)
        #expect(await log.intents.isEmpty)
    }

    @Test
    func aPaperCapturedIntoTheOpenSpaceAsksForItsPDF() async throws {
        let space = try CaptureTestSpace.make()
        defer {
            space.remove()
        }
        let open = CaptureSampleSpaces.context(client: VaultClient(workspace: space.workspace))
        var requested: [String] = []
        func panel(in context: CaptureContext, returning type: ObjectType) -> CapturePanelModel {
            let panel = CapturePanelModel(context: { context }) { _, _ in
                CaptureResult(id: "captured-\(type)", objectType: type, title: "t", isNew: true)
            }
            panel.onPaperImported = { requested.append($0) }
            return panel
        }

        let paper = panel(in: open, returning: .paper)
        paper.edit("https://arxiv.org/abs/1706.03762")
        await paper.save()
        let idea = panel(in: open, returning: .idea)
        idea.edit("A thought")
        await idea.save()
        let elsewhere = panel(in: CaptureSampleSpaces.context(), returning: .paper)
        elsewhere.edit("https://arxiv.org/abs/1706.03762")
        await elsewhere.save()

        #expect(requested == ["captured-paper"])
    }

    @Test
    func theMenuEntriesCheckTheCurrentSpaceAndKeepItEnabled() {
        let entries = CaptureSpaceEntry.entries(
            spaces: [CaptureSampleSpaces.thesis, CaptureSampleSpaces.missing],
            checkedPath: CaptureSampleSpaces.missing.path,
            keepsCheckedEnabled: true
        )
        #expect(entries.map(\.isChecked) == [false, true])
        #expect(entries.map(\.isEnabled) == [true, true])
        let strict = CaptureSpaceEntry.entries(
            spaces: [CaptureSampleSpaces.thesis, CaptureSampleSpaces.missing],
            checkedPath: CaptureSampleSpaces.missing.path,
            keepsCheckedEnabled: false
        )
        #expect(strict.map(\.isEnabled) == [true, false])
        #expect(CaptureSpaceEntry.entries(spaces: [], checkedPath: nil, keepsCheckedEnabled: true).isEmpty)
    }
}
