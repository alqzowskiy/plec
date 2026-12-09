import AppKit
import Foundation
import PlecCore
import SwiftUI
import Testing

@testable import Plec

struct SnapshotWindow {
    let window: NSWindow

    init(size: CGSize, appearance: NSAppearance.Name, content: some View) {
        let hosting = NSHostingView(rootView: content)
        hosting.sceneBridgingOptions = [.all]
        let screen = Self.targetScreen
        let origin = Self.originOnSecondaryScreen
        window = NSWindow(
            contentRect: NSRect(origin: origin, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false,
            screen: screen
        )
        window.isReleasedWhenClosed = false
        TestWindowConcealer.conceal(window)
        window.collectionBehavior = [.transient, .ignoresCycle]
        window.appearance = NSAppearance(named: appearance)
        window.contentView = hosting
        window.setContentSize(size)
        window.setFrameOrigin(origin)
        window.orderFrontRegardless()
        TestWindowConcealer.conceal(window)
        if window.frame.origin != origin {
            window.setFrameOrigin(origin)
        }
    }

    private static var targetScreen: NSScreen? {
        let screens = NSScreen.screens
        return screens.count > 1 ? screens[1] : screens.first
    }

    private static var originOnSecondaryScreen: CGPoint {
        let frame = targetScreen?.visibleFrame ?? .zero
        return CGPoint(x: frame.minX + 40, y: frame.minY + 40)
    }

    var isConcealedAwayFromTheMainScreen: Bool {
        let screens = NSScreen.screens
        guard window.alphaValue == 0, window.ignoresMouseEvents else {
            return false
        }
        guard screens.count > 1 else {
            return true
        }
        return !screens[0].frame.intersects(window.frame)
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

    @discardableResult
    func write(named name: String) -> URL? {
        guard let data = image()?.representation(using: .png, properties: [:]) else {
            return nil
        }
        let folder = SnapshotStore.folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "\(name).png")
        try? data.write(to: file)
        return file
    }

    func close() {
        window.close()
    }
}

enum SnapshotStore {
    static var folder: URL {
        URL(fileURLWithPath: "/tmp", isDirectory: true).appending(path: "plec-snapshots")
    }
}

struct SampleVault {
    let root: URL
    let model: AppModel
    let paperID: String
    let conceptID: String
    let ideaID: String

    static func make() async throws -> SampleVault {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "plec-sample-\(UUID().uuidString)")
        let model = AppModel()
        await model.openVault(at: root.path(percentEncoded: false), seedsStarterData: true)
        let client = try #require(model.client)
        let created = try await client.perform { workspace in
            let concept = try workspace.createObject(
                draft: ObjectDraft(
                    objectType: .concept,
                    title: "Semantic diversity",
                    fields: [
                        Field(name: "aliases", value: .list(values: ["idea diversity"])),
                        Field(
                            name: "directions",
                            value: .list(values: ["AI Homogenization", "Information Theory"])
                        ),
                    ],
                    tags: ["metrics"],
                    body: "How far apart outputs are in embedding space."
                )
            )
            let paper = try workspace.createObject(
                draft: ObjectDraft(
                    objectType: .paper,
                    title: "Homogenization effects of large language models on human creative ideation",
                    fields: [
                        Field(
                            name: "authors",
                            value: .list(values: ["Barrett Anderson", "Jash Shah", "Max Kreminski"])
                        ),
                        Field(name: "year", value: .integer(value: 2024)),
                        Field(name: "venue", value: .text(value: "C&C 2024")),
                        Field(name: "directions", value: .list(values: ["AI Homogenization"])),
                        Field(name: "stance", value: .text(value: "supports")),
                        Field(name: "status", value: .text(value: "reading")),
                        Field(
                            name: "abstract",
                            value: .text(
                                value:
                                    "Large language models are now being used in a wide variety of contexts, including as creativity support tools. Different users tend to produce less semantically distinct ideas with ChatGPT than with an alternative tool."
                            )
                        ),
                    ],
                    tags: ["diversity", "creativity"],
                    body:
                        "## Key result\n\nIdeas become more similar *across* users, see [[Semantic diversity]].\n\n- Compare with [[Directions/Mode Collapse]]\n- Relevant to [[Main hypothesis]]\n\nDistance is measured as $d = 1 - \\cos(u, v)$.\n"
                )
            )
            let second = try workspace.createObject(
                draft: ObjectDraft(
                    objectType: .paper,
                    title: "A Roadmap to Pluralistic Alignment",
                    fields: [
                        Field(name: "authors", value: .list(values: ["Taylor Sorensen", "Jared Moore"])),
                        Field(name: "year", value: .integer(value: 2024)),
                        Field(name: "directions", value: .list(values: ["Pluralistic Alignment"])),
                    ],
                    tags: ["alignment"],
                    body: ""
                )
            )
            let idea = try workspace.createObject(
                draft: ObjectDraft(
                    objectType: .idea,
                    title: "Collect rare strategies with active learning",
                    fields: [
                        Field(name: "status", value: .text(value: "developing")),
                        Field(name: "pipeline_stage", value: .text(value: "collect")),
                    ],
                    tags: [],
                    body: "Use disagreement between annotators as the acquisition signal."
                )
            )
            let board = try workspace.readBoard(board: "Pipeline")
            let metrics = boardMetrics()
            var nodes = board.nodes
            var edges = board.edges
            let cards = [(paper, 0, 0), (second, 0, 1), (idea, 2, 0)]
            var cardIDs: [String] = []
            for (object, sectionIndex, row) in cards {
                let section = board.nodes[sectionIndex]
                let cardID = newBoardElementId()
                cardIDs.append(cardID)
                nodes.append(
                    BoardNode(
                        id: cardID,
                        kind: .object,
                        x: section.x + metrics.sectionPadding,
                        y: section.y + metrics.sectionPadding
                            + Int64(row) * (metrics.objectCardHeight + metrics.cardGap),
                        width: metrics.objectCardWidth,
                        height: metrics.objectCardHeight,
                        color: nil,
                        text: nil,
                        file: object.path,
                        url: nil,
                        label: nil,
                        objectId: object.id,
                        stage: nil,
                        card: nil
                    )
                )
            }
            let gaps = board.nodes[1]
            nodes.append(
                BoardNode(
                    id: newBoardElementId(),
                    kind: .text,
                    x: gaps.x + metrics.sectionPadding,
                    y: gaps.y + metrics.sectionPadding,
                    width: metrics.textCardWidth,
                    height: metrics.textCardHeight,
                    color: nil,
                    text: "Which strategies are missing from the data?",
                    file: nil,
                    url: nil,
                    label: nil,
                    objectId: nil,
                    stage: nil,
                    card: nil
                )
            )
            edges.append(
                BoardEdge(
                    id: newBoardElementId(),
                    fromNode: cardIDs[0],
                    toNode: cardIDs[2],
                    fromSide: "right",
                    toSide: "left",
                    label: "motivates",
                    color: nil
                )
            )
            _ = try workspace.saveBoard(
                board: "Pipeline",
                nodes: nodes,
                edges: edges,
                expectedRevision: board.revision
            )
            _ = try workspace.linkObjects(sourceId: paper.id, targetId: idea.id, relationType: .supports)
            _ = try workspace.linkObjects(sourceId: second.id, targetId: paper.id, relationType: .buildsOn)
            return (paper.id, concept.id, idea.id)
        }
        await model.refreshSidebar()
        return SampleVault(
            root: root,
            model: model,
            paperID: created.0,
            conceptID: created.1,
            ideaID: created.2
        )
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}

@Suite(.serialized)
struct WindowSnapshotTests {
    private static let windowSize = CGSize(width: 1280, height: 800)

    private static var scratchDefaults: UserDefaults {
        UserDefaults(suiteName: "plec-snapshot-tests") ?? .standard
    }

    private func snapshotPanel(_ name: String, size: CGSize, content: some View) async {
        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let window = SnapshotWindow(size: size, appearance: appearance, content: content)
            await window.settle(.milliseconds(500))
            window.write(named: "\(name)-\(suffix)")
            window.close()
        }
    }

    @Test
    func onboardingUpdatesAndReleaseNotesRender() async throws {
        let vault = try await SampleVault.make()
        defer {
            vault.remove()
        }
        await snapshotPanel(
            "onboarding",
            size: CGSize(width: 600, height: 520),
            content: OnboardingView {}.environment(vault.model)
        )
        await snapshotPanel(
            "onboarding-agents",
            size: CGSize(width: 600, height: 520),
            content: OnboardingView(startingAt: .agents) {}.environment(vault.model)
        )
        let release = ReleaseInfo(
            version: "0.2.0",
            notes: "",
            sections: [
                ChangelogSection(
                    title: "Added",
                    items: ["Reading and annotating PDF files.", "Import from Semantic Scholar."]
                ),
                ChangelogSection(title: "Fixed", items: ["Cards keep their place when a section grows."]),
            ],
            pageUrl: "https://example.org",
            published: "2027-01-15T10:00:00Z",
            packageUrl: nil,
            packageChecksum: nil
        )
        await snapshotPanel(
            "release-notes",
            size: CGSize(width: 480, height: 260),
            content: ReleaseNotesView(sections: release.sections).padding(20)
        )
        await snapshotPanel(
            "whats-new",
            size: CGSize(width: 540, height: 560),
            content: WhatsNewView()
        )
        await snapshotPanel(
            "first-space",
            size: CGSize(width: 900, height: 640),
            content: FirstSpaceView().environment(AppModel())
        )
        await snapshotPanel(
            "settings-agents",
            size: CGSize(width: 560, height: 520),
            content: AgentSettingsView().environment(vault.model)
        )
        await snapshotPanel(
            "settings-general",
            size: CGSize(width: 560, height: 360),
            content: GeneralSettingsView()
                .environment(vault.model)
                .environment(UpdateModel(defaults: Self.scratchDefaults))
        )
    }

    private func snapshot(
        _ name: String,
        of vault: SampleVault,
        appearance: NSAppearance.Name
    ) async throws {
        let window = SnapshotWindow(
            size: Self.windowSize,
            appearance: appearance,
            content: RootView()
                .environment(vault.model)
                .environment(UpdateModel(defaults: Self.scratchDefaults))
        )
        await window.settle()
        #expect(window.isConcealedAwayFromTheMainScreen)
        let bitmap = try #require(window.image())
        #expect(bitmap.pixelsWide > 0 && bitmap.pixelsHigh > 0)
        window.write(named: name)
        window.close()
    }

    @Test
    func mainScreensRenderInBothAppearances() async throws {
        let vault = try await SampleVault.make()
        defer {
            vault.remove()
        }
        #expect(vault.model.phase == .ready)
        #expect(vault.model.counts.papers == 2)

        #expect(vault.model.selection == .home)
        try await snapshot("home-light", of: vault, appearance: .aqua)
        try await snapshot("home-dark", of: vault, appearance: .darkAqua)

        vault.model.selection = .objects(.paper)
        vault.model.selectedObjectID = vault.paperID
        try await snapshot("papers-light", of: vault, appearance: .aqua)
        try await snapshot("papers-dark", of: vault, appearance: .darkAqua)

        for (name, appearance) in [("sidebar-light", NSAppearance.Name.aqua), ("sidebar-dark", .darkAqua)] {
            let sidebar = SnapshotWindow(
                size: CGSize(width: 260, height: 560),
                appearance: appearance,
                content: SidebarView().environment(vault.model)
            )
            await sidebar.settle(.milliseconds(500))
            sidebar.write(named: name)
            sidebar.close()
        }

        vault.model.selection = .objects(.concept)
        vault.model.selectedObjectID = vault.conceptID
        try await snapshot("concepts-light", of: vault, appearance: .aqua)

        vault.model.selection = .objects(.idea)
        vault.model.selectedObjectID = vault.ideaID
        try await snapshot("ideas-dark", of: vault, appearance: .darkAqua)

        vault.model.selection = .objects(.direction)
        vault.model.selectedObjectID = nil
        try await snapshot("directions-light", of: vault, appearance: .aqua)

        vault.model.selection = .trash
        try await snapshot("trash-light", of: vault, appearance: .aqua)

        vault.model.selection = .objects(.paper)
        vault.model.selectedObjectID = vault.paperID
        vault.model.isQuickOpenPresented = true
        try await snapshot("quick-open-light", of: vault, appearance: .aqua)
        try await snapshot("quick-open-dark", of: vault, appearance: .darkAqua)
        vault.model.isQuickOpenPresented = false

        let boardPath = try #require(vault.model.boards.first { $0.name == "Pipeline" }?.path)
        vault.model.selection = .board(boardPath)
        try await snapshot("board-light", of: vault, appearance: .aqua)
        try await snapshot("board-dark", of: vault, appearance: .darkAqua)
    }
}
