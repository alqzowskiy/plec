import AppKit
import Foundation
import PlecCore
import SwiftUI
import Testing

@testable import Plec

@MainActor
enum ListViewRender {
    static var folder: URL {
        SnapshotStore.folder.appending(path: "views", directoryHint: .isDirectory)
    }

    static func image(
        of content: some View,
        size: CGSize,
        appearance: NSAppearance.Name,
        named name: String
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
        for _ in 0..<8 {
            hosting.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(50))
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
}

@MainActor
@Suite(.serialized)
struct ListViewSnapshotTests {
    private static let appearances: [(String, NSAppearance.Name)] = [("light", .aqua), ("dark", .darkAqua)]

    private func column(_ model: AppModel, _ list: ObjectListModel) -> some View {
        ContentColumn()
            .environment(model)
            .environment(list)
    }

    @Test
    func theTableDrawsItsRowsAndFollowsTheFilter() async throws {
        let vault = try await SampleVault.make()
        defer {
            vault.remove()
        }
        let model = vault.model
        model.selection = .objects(.paper)
        model.selectedObjectID = nil
        model.showList(as: .table, for: .paper)
        #expect(model.wideListMode == .table)
        let list = ObjectListModel()
        await list.load(client: try #require(model.client), selection: .objects(.paper))
        #expect(list.visibleItems.count == 2)
        let size = CGSize(width: 980, height: 320)

        for (suffix, appearance) in Self.appearances {
            list.searchText = ""
            let full = try #require(
                await ListViewRender.image(
                    of: column(model, list),
                    size: size,
                    appearance: appearance,
                    named: "table-papers-\(suffix)"
                )
            )
            #expect(OffscreenSnapshot.distinctColors(in: full) > 8)
            list.searchText = "#alignment"
            #expect(list.visibleItems.count == 1)
            let filtered = try #require(
                await ListViewRender.image(
                    of: column(model, list),
                    size: size,
                    appearance: appearance,
                    named: "table-papers-filtered-\(suffix)"
                )
            )
            #expect(HiddenRender.differingPixels(full, filtered) > 150)
        }
        list.searchText = ""

        model.listViews.update(inSpace: model.vaultPath, type: .paper) { $0.hiddenColumns = ["field.authors", "field.url"] }
        let fewer = try #require(
            await ListViewRender.image(
                of: column(model, list),
                size: size,
                appearance: .darkAqua,
                named: "table-papers-fewer-columns-dark"
            )
        )
        model.listViews.update(inSpace: model.vaultPath, type: .paper) { $0.hiddenColumns = [] }
        let all = try #require(
            await ListViewRender.image(
                of: column(model, list),
                size: size,
                appearance: .darkAqua,
                named: "table-papers-all-columns-dark"
            )
        )
        #expect(HiddenRender.differingPixels(fewer, all) > 150)
    }

    @Test
    func theKanbanDrawsALanePerChoiceAndMovesCards() async throws {
        let vault = try await SampleVault.make()
        defer {
            vault.remove()
        }
        let model = vault.model
        let client = try #require(model.client)
        _ = try await client.perform { workspace in
            for (title, status) in [("Rank by rarity", "raw"), ("Ask annotators twice", "tested")] {
                _ = try workspace.createObject(
                    draft: ObjectDraft(
                        objectType: .idea,
                        title: title,
                        fields: [Field(name: "status", value: .text(value: status))],
                        tags: [],
                        body: ""
                    )
                )
            }
        }
        model.selection = .objects(.idea)
        model.selectedObjectID = nil
        model.showList(as: .kanban, for: .idea)
        #expect(model.wideListMode == .kanban)
        let list = ObjectListModel()
        await list.load(client: client, selection: .objects(.idea))
        let size = CGSize(width: 1120, height: 380)

        var before: NSBitmapImageRep?
        for (suffix, appearance) in Self.appearances {
            let board = try #require(
                await ListViewRender.image(
                    of: column(model, list),
                    size: size,
                    appearance: appearance,
                    named: "kanban-ideas-\(suffix)"
                )
            )
            #expect(OffscreenSnapshot.distinctColors(in: board) > 8)
            before = board
        }

        let stage = try #require(model.fields(for: .idea).first { $0.name == "pipeline_stage" })
        model.group(.idea, by: stage)
        let regrouped = try #require(
            await ListViewRender.image(
                of: column(model, list),
                size: size,
                appearance: .darkAqua,
                named: "kanban-ideas-by-stage-dark"
            )
        )
        #expect(HiddenRender.differingPixels(try #require(before), regrouped) > 150)
    }

    @Test
    func theWholeWindowShowsTheTableBesideTheDetail() async throws {
        let vault = try await SampleVault.make()
        defer {
            vault.remove()
        }
        let model = vault.model
        model.showList(as: .table, for: .paper)
        model.showList(as: .kanban, for: .idea)
        let shots: [(String, SidebarSelection, String?, CGSize)] = [
            ("window-table-papers", .objects(.paper), nil, CGSize(width: 1280, height: 760)),
            ("window-table-papers-detail", .objects(.paper), vault.paperID, CGSize(width: 1440, height: 800)),
            ("window-table-papers-overlay", .objects(.paper), vault.paperID, CGSize(width: 1080, height: 760)),
            ("window-kanban-ideas", .objects(.idea), nil, CGSize(width: 1280, height: 760)),
        ]
        for (name, selection, objectID, size) in shots {
            model.selection = selection
            model.selectedObjectID = objectID
            for (suffix, appearance) in Self.appearances {
                let window = SnapshotWindow(
                    size: size,
                    appearance: appearance,
                    content: RootView()
                        .environment(model)
                        .environment(UpdateModel(defaults: UserDefaults(suiteName: "plec.tests.list-views") ?? .standard))
                )
                await window.settle()
                #expect(window.isConcealedAwayFromTheMainScreen)
                let image = try #require(window.image())
                #expect(image.pixelsWide > 0)
                window.write(named: "\(name)-\(suffix)")
                window.close()
            }
        }
    }
}
