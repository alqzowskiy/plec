import AppKit
import Foundation
import PlecCore
import SwiftUI
import Testing

@testable import Plec

@MainActor
enum HiddenRender {
    static var folder: URL {
        SnapshotStore.folder.appending(path: "agent", directoryHint: .isDirectory)
    }

    static func image(
        of content: some View,
        size: CGSize,
        appearance: NSAppearance.Name,
        named name: String,
        settle: Duration = .milliseconds(240)
    ) async -> NSBitmapImageRep? {
        let root = content
            .frame(width: size.width, height: size.height)
            .background(Palette.sunken)
        let hosting = NSHostingView(rootView: root)
        hosting.appearance = NSAppearance(named: appearance)
        let window = NSWindow(
            contentRect: CGRect(x: -30000, y: -30000, width: size.width, height: size.height),
            styleMask: [.borderless],
            backing: .buffered,
            defer: true
        )
        window.isReleasedWhenClosed = false
        TestWindowConcealer.conceal(window)
        window.appearance = NSAppearance(named: appearance)
        window.contentView = hosting
        hosting.frame = CGRect(origin: .zero, size: size)
        defer {
            window.contentView = nil
            window.close()
        }
        for _ in 0..<6 {
            hosting.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: settle / 6)
        }
        #expect(!window.isVisible)
        guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
            return nil
        }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        if let data = bitmap.representation(using: .png, properties: [:]) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? data.write(to: folder.appending(path: "\(name).png"))
        }
        return bitmap
    }

    static func differingPixels(_ first: NSBitmapImageRep, _ second: NSBitmapImageRep) -> Int {
        guard first.pixelsWide == second.pixelsWide, first.pixelsHigh == second.pixelsHigh else {
            return Int.max
        }
        var count = 0
        for x in stride(from: 0, to: first.pixelsWide, by: 2) {
            for y in stride(from: 0, to: first.pixelsHigh, by: 2) {
                if packed(first.colorAt(x: x, y: y)) != packed(second.colorAt(x: x, y: y)) {
                    count += 1
                }
            }
        }
        return count
    }

    private static func packed(_ color: NSColor?) -> UInt32 {
        guard let color = color?.usingColorSpace(.sRGB) else {
            return 0
        }
        return UInt32(color.redComponent * 255) << 16 | UInt32(color.greenComponent * 255) << 8
            | UInt32(color.blueComponent * 255)
    }
}

@MainActor
@Suite(.serialized)
struct AgentActivitySnapshotTests {
    private static let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private static let appearances: [(String, NSAppearance.Name)] = [("light", .aqua), ("dark", .darkAqua)]

    private func notice(_ entries: [ActivityEntry]) throws -> AgentNotice {
        try #require(AgentNotice.receiving(entries, into: nil, at: Self.start))
    }

    @Test
    func toastsRenderForNamedAndUnnamedAgents() async throws {
        let toasts = [
            ("toast-claude-created", try notice([journalEntry("a", actor: "Claude Code", subject: "Entropy")])),
            (
                "toast-agent-changed",
                try notice([
                    journalEntry("c", action: .updated, actor: "Agent"),
                    journalEntry("b", action: .updated, actor: "Agent"),
                    journalEntry("a", action: .linked, actor: "Agent"),
                ])
            ),
            (
                "toast-long-title",
                try notice([
                    journalEntry(
                        "l",
                        actor: "Gemini CLI",
                        subject: "Homogenization effects of large language models on human creative ideation"
                    )
                ])
            ),
        ]
        for (name, shown) in toasts {
            for (suffix, appearance) in Self.appearances {
                let content = try #require(
                    await HiddenRender.image(
                        of: AgentNoticeContent(notice: shown, onShow: {}),
                        size: CGSize(width: 560, height: 72),
                        appearance: appearance,
                        named: "\(name)-content-\(suffix)"
                    )
                )
                #expect(OffscreenSnapshot.distinctColors(in: content) > 6)
                let toast = await HiddenRender.image(
                    of: AgentNoticeView(notice: shown, onShow: {}),
                    size: CGSize(width: 560, height: 72),
                    appearance: appearance,
                    named: "\(name)-\(suffix)"
                )
                #expect(toast != nil)
            }
        }
    }

    @Test
    func theSidebarBadgeShowsUnseenChanges() async throws {
        for (suffix, appearance) in Self.appearances {
            let row = { (unseen: Int) in
                SidebarRow(
                    title: "Agent Activity",
                    symbol: "clock.arrow.circlepath",
                    unseen: unseen,
                    isSelected: false
                ) {}
                .frame(width: 220)
            }
            let plain = try #require(
                await HiddenRender.image(
                    of: row(0),
                    size: CGSize(width: 240, height: 40),
                    appearance: appearance,
                    named: "sidebar-row-plain-\(suffix)"
                )
            )
            let badged = try #require(
                await HiddenRender.image(
                    of: row(3),
                    size: CGSize(width: 240, height: 40),
                    appearance: appearance,
                    named: "sidebar-row-unseen-\(suffix)"
                )
            )
            let many = try #require(
                await HiddenRender.image(
                    of: row(240),
                    size: CGSize(width: 240, height: 40),
                    appearance: appearance,
                    named: "sidebar-row-unseen-many-\(suffix)"
                )
            )
            #expect(HiddenRender.differingPixels(plain, badged) > 20)
            #expect(HiddenRender.differingPixels(badged, many) > 4)
        }
    }

    @Test
    func theLocalGraphPulsesAroundAChangedNode() async throws {
        let vault = try await SampleVault.make()
        defer {
            vault.remove()
        }
        let client = try #require(vault.model.client)
        let paperID = vault.paperID
        let data = try await client.perform { try $0.localGraph(id: paperID) }
        #expect(data.nodes.count > 1)
        let size = CGSize(width: 320, height: 220)
        let quiet = try #require(
            await HiddenRender.image(
                of: GraphView(data: data, highlightedID: paperID, showsControls: false) { _ in },
                size: size,
                appearance: .darkAqua,
                named: "local-graph-quiet",
                settle: .milliseconds(600)
            )
        )
        var pulses = AgentPulses()
        pulses.start(data.nodes.map(\.id), at: Date())
        let pulsing = try #require(
            await HiddenRender.image(
                of: GraphView(data: data, highlightedID: paperID, showsControls: false, agentPulses: pulses) { _ in },
                size: size,
                appearance: .darkAqua,
                named: "local-graph-pulsing",
                settle: .milliseconds(600)
            )
        )
        #expect(OffscreenSnapshot.distinctColors(in: quiet) > 4)
        #expect(HiddenRender.differingPixels(quiet, pulsing) > 40)
    }

    @Test
    func theToastSitsAtTheBottomOfTheWindow() async throws {
        let vault = try await SampleVault.make()
        defer {
            vault.remove()
        }
        let agent = try Workspace.open(
            path: vault.root.path(percentEncoded: false),
            language: .english,
            seedsStarterData: false
        )
        agent.setActor(name: "Claude Code", session: "session-under-test")
        _ = try agent.updateObject(
            id: vault.conceptID,
            patch: ObjectPatch(
                title: nil,
                changedFields: [],
                clearedFields: [],
                tags: ["agents"],
                body: nil
            ),
            expectedRevision: try agent.getObject(id: vault.conceptID).revision
        )
        await vault.model.agentActivity.refresh()
        #expect(vault.model.agentActivity.notice?.message == "Claude Code changed “Semantic diversity”")
        #expect(vault.model.agentActivity.unseenCount == 1)

        for (suffix, appearance) in Self.appearances {
            let window = SnapshotWindow(
                size: CGSize(width: 1280, height: 800),
                appearance: appearance,
                content: RootView()
                    .environment(vault.model)
                    .environment(UpdateModel(defaults: UserDefaults(suiteName: "plec.tests.agent-toast") ?? .standard))
            )
            await window.settle()
            #expect(window.isConcealedAwayFromTheMainScreen)
            #expect(window.image() != nil)
            window.write(named: "agent-toast-home-\(suffix)")
            window.close()
        }
    }
}
