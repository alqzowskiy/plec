import AppKit
import Foundation
import PluraCore
import SwiftUI
import Testing

@testable import Plura

private struct PanelBackdrop: View {
    let model: CapturePanelModel

    var body: some View {
        ZStack(alignment: .top) {
            LinearGradient(
                colors: [Color(red: 0.34, green: 0.42, blue: 0.62), Color(red: 0.66, green: 0.52, blue: 0.64)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            CapturePanelView(model: model)
                .padding(.top, 36)
        }
    }
}

@Suite(.serialized)
struct CaptureSnapshotTests {
    private static var scratchDefaults: UserDefaults {
        UserDefaults(suiteName: "plura-capture-snapshot-tests") ?? .standard
    }

    private func store(_ window: SnapshotWindow, _ name: String) {
        window.write(named: name)
        guard let data = window.image()?.representation(using: .png, properties: [:]) else {
            return
        }
        let folder = URL(fileURLWithPath: "/tmp/plura-capture-snapshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: folder.appending(path: "\(name).png"))
    }

    private func panelModel(
        _ text: String,
        context: CaptureContext = CaptureSampleSpaces.context(),
        failure: (any Error)? = nil,
        gate: CaptureGate? = nil
    ) -> CapturePanelModel {
        let model = CapturePanelModel(context: { context }) { _, _ in
            await gate?.wait()
            if let failure {
                throw failure
            }
            return CaptureResult(id: "x", objectType: .idea, title: "t", isNew: true)
        }
        model.edit(text)
        return model
    }

    private func render(
        _ name: String,
        model: CapturePanelModel,
        size: CGSize = CGSize(width: 700, height: 300)
    ) async {
        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let window = SnapshotWindow(size: size, appearance: appearance, content: PanelBackdrop(model: model))
            await window.settle(.milliseconds(600))
            #expect(window.image() != nil)
            store(window, "capture-panel-\(name)-\(suffix)")
            window.close()
        }
    }

    @Test
    func theEmptyPanelRenders() async {
        await render("empty", model: panelModel(""), size: CGSize(width: 700, height: 220))
    }

    @Test
    func anIdeaWithTagsRenders() async {
        await render(
            "idea",
            model: panelModel("Try contrastive loss for rare strategies #ml #diversity"),
            size: CGSize(width: 700, height: 220)
        )
    }

    @Test
    func anArxivLinkRenders() async {
        await render(
            "arxiv",
            model: panelModel("https://arxiv.org/abs/1706.03762 #reading"),
            size: CGSize(width: 700, height: 220)
        )
    }

    @Test
    func aLongMultiLineThoughtGrowsAndScrolls() async {
        let lines = [
            "Check whether annotator disagreement can drive active learning",
            "The pipeline needs a cheap proxy for rare strategies.",
            "Compare against uncertainty sampling.",
            "Look at how the homogenization paper measures distance.",
            "Ask about the dataset license.",
            "Write down the failure cases first.",
            "Plan one pilot with ten participants.",
            "Then decide whether to scale up. #plan",
        ]
        await render("multiline", model: panelModel(lines.joined(separator: "\n")), size: CGSize(width: 700, height: 360))
    }

    @Test
    func aSendingPanelShowsProgress() async {
        let gate = CaptureGate()
        let model = panelModel("https://arxiv.org/abs/2401.01234v2", gate: gate)
        let saving = Task {
            await model.save()
        }
        while !model.isSaving {
            await Task.yield()
        }
        await render("saving", model: model, size: CGSize(width: 700, height: 220))
        await gate.open()
        await saving.value
    }

    @Test
    func aFailureStaysInThePanelInRed() async {
        let model = panelModel(
            "https://arxiv.org/abs/1706.03762",
            failure: PluraFailure.Network(message: "arXiv could not be reached. Check your connection and try again.")
        )
        await model.save()
        #expect(model.failure != nil)
        #expect(model.text == "https://arxiv.org/abs/1706.03762")
        await render("error", model: model, size: CGSize(width: 700, height: 240))
    }

    @Test
    func theSpaceMenuShowsAnotherSpaceChosen() async {
        let model = panelModel("Send this one to the reading list")
        model.choose(CaptureSampleSpaces.reading)
        await render("other-space", model: model, size: CGSize(width: 700, height: 220))
    }

    @Test
    func aSingleSpaceShowsItsNameWithoutAMenu() async {
        let model = panelModel(
            "Only one space exists",
            context: CaptureSampleSpaces.context(spaces: [CaptureSampleSpaces.thesis])
        )
        await render("single-space", model: model, size: CGSize(width: 700, height: 220))
    }

    @Test
    func withoutASpaceThePanelAsksToCreateOne() async {
        let model = panelModel("", context: CaptureSampleSpaces.context(phase: .needsSpace, spaces: [], current: ""))
        await render("needs-space", model: model, size: CGSize(width: 700, height: 240))
    }

    @Test
    func theSettingsTabRenders() async {
        let scratch = ScratchDefaults()
        defer {
            scratch.remove()
        }
        let controller = CaptureController(defaults: scratch.defaults, hotKeys: FakeHotKeys(), isLive: true)
        controller.start()
        let view = CaptureSettingsView(controller: controller)
        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let window = SnapshotWindow(size: CGSize(width: 560, height: 400), appearance: appearance, content: view)
            await window.settle(.milliseconds(500))
            store(window, "capture-settings-\(suffix)")
            window.close()
        }
    }

    @Test
    func theSettingsTabShowsAShortcutConflict() async {
        let scratch = ScratchDefaults()
        defer {
            scratch.remove()
        }
        let hotKeys = FakeHotKeys()
        let taken = CaptureShortcut(keyCode: 49, modifiers: [.command])
        hotKeys.failures[taken] = .taken
        let controller = CaptureController(defaults: scratch.defaults, hotKeys: hotKeys, isLive: true)
        controller.start()
        #expect(!controller.setShortcut(taken))
        let view = CaptureSettingsView(controller: controller)
        let window = SnapshotWindow(size: CGSize(width: 560, height: 420), appearance: .aqua, content: view)
        await window.settle(.milliseconds(500))
        store(window, "capture-settings-conflict-light")
        window.close()
    }

    private func addInboxItems(to vault: SampleVault) async throws {
        let client = try #require(vault.model.client)
        try await client.perform { workspace in
            let ideas = [
                "Try contrastive loss on the rare strategies #ml",
                "Ask the authors for the annotation guide\nThey mention it in section 4.",
                "Why does the homogenization effect vanish with temperature above one? #question",
            ]
            for idea in ideas {
                _ = try CaptureWriter.save(try #require(CaptureIntent.parse(idea)), in: workspace)
            }
            _ = try CaptureWriter.save(
                try #require(CaptureIntent.parse("https://arxiv.org/abs/1706.03762")),
                in: workspace,
                importer: CaptureFakeArxiv.importer()
            )
        }
        await vault.model.refreshSidebar()
    }

    @Test
    func theHomePageShowsTheInbox() async throws {
        let vault = try await SampleVault.make()
        defer {
            vault.remove()
        }
        try await addInboxItems(to: vault)
        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let window = SnapshotWindow(
                size: CGSize(width: 1280, height: 800),
                appearance: appearance,
                content: RootView()
                    .environment(vault.model)
                    .environment(UpdateModel(defaults: Self.scratchDefaults))
            )
            await window.settle()
            store(window, "capture-home-inbox-\(suffix)")
            window.close()
        }
        let client = try #require(vault.model.client)
        let inbox = try await client.perform { try CaptureWriter.inbox(in: $0) }
        #expect(inbox.total == 4)
    }

    @Test
    func theInboxTakesNoRoomWhenItIsEmpty() async throws {
        let vault = try await SampleVault.make()
        defer {
            vault.remove()
        }
        let withSection = NSHostingView(
            rootView: VStack(alignment: .leading, spacing: 26) {
                Text(verbatim: "above")
                InboxSection().environment(vault.model)
                Text(verbatim: "below")
            }
            .frame(width: 400)
        )
        let without = NSHostingView(
            rootView: VStack(alignment: .leading, spacing: 26) {
                Text(verbatim: "above")
                Text(verbatim: "below")
            }
            .frame(width: 400)
        )
        #expect(withSection.fittingSize == without.fittingSize)
    }

    @Test
    func theInboxAppearsOnceItsItemsAreLoadedAndStaysHiddenWhenEmpty() async throws {
        let vault = try await SampleVault.make()
        defer {
            vault.remove()
        }
        let empty = SnapshotWindow(
            size: CGSize(width: 800, height: 400),
            appearance: .aqua,
            content: stackedInbox(vault)
        )
        await empty.settle(.milliseconds(600))
        let emptyHeight = inboxHeight(of: empty)
        empty.close()
        let plain = SnapshotWindow(
            size: CGSize(width: 800, height: 400),
            appearance: .aqua,
            content: VStack(alignment: .leading, spacing: 26) {
                Text(verbatim: "above")
                Text(verbatim: "below")
            }
            .frame(width: 600)
        )
        await plain.settle(.milliseconds(300))
        #expect(emptyHeight == inboxHeight(of: plain))
        plain.close()

        try await addInboxItems(to: vault)
        let filled = SnapshotWindow(
            size: CGSize(width: 800, height: 400),
            appearance: .aqua,
            content: stackedInbox(vault)
        )
        await filled.settle(.milliseconds(900))
        #expect(inboxHeight(of: filled) > emptyHeight + 150)
        store(filled, "capture-inbox-card-light")
        filled.close()
    }

    private func stackedInbox(_ vault: SampleVault) -> some View {
        VStack(alignment: .leading, spacing: 26) {
            Text(verbatim: "above")
            InboxSection()
            Text(verbatim: "below")
        }
        .environment(vault.model)
        .frame(width: 600)
    }

    private func inboxHeight(of window: SnapshotWindow) -> CGFloat {
        window.window.contentView?.fittingSize.height ?? -1
    }

    @Test
    func theInboxCardHasAHeightWhenItHoldsItems() async throws {
        let vault = try await SampleVault.make()
        defer {
            vault.remove()
        }
        let client = try #require(vault.model.client)
        let page = try await client.perform { workspace in
            _ = try CaptureWriter.save(try #require(CaptureIntent.parse("One")), in: workspace)
            return try CaptureWriter.inbox(in: workspace)
        }
        let card = NSHostingView(
            rootView: InboxCard(items: page.items, total: Int(page.total), onOpen: { _ in }, onDone: { _ in }, onShowAll: {})
                .frame(width: 600)
        )
        #expect(card.fittingSize.height > 40)
    }
}
