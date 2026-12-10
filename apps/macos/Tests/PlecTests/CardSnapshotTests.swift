import AppKit
import Foundation
import PlecCore
import SwiftUI
import Testing

@testable import Plec

@Suite(.serialized)
struct CardSnapshotTests {
    private static let defaults = UserDefaults(suiteName: "plec-card-snapshot-tests") ?? .standard

    private func snapshot(_ name: String, size: CGSize, content: some View) async {
        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let window = SnapshotWindow(size: size, appearance: appearance, content: content)
            await window.settle()
            #expect(window.isConcealedAwayFromTheMainScreen)
            window.write(named: "cards-\(name)-\(suffix)")
            window.close()
        }
    }

    @Test
    func cardsRenderWithTheirPropertiesAndGuidance() async throws {
        let vault = try await SampleVault.make()
        defer {
            vault.remove()
        }
        let client = try #require(vault.model.client)
        await snapshot(
            "concept",
            size: CGSize(width: 820, height: 720),
            content: ObjectDetailView(objectID: vault.conceptID, client: client).environment(vault.model)
        )
        await snapshot(
            "idea",
            size: CGSize(width: 820, height: 720),
            content: ObjectDetailView(objectID: vault.ideaID, client: client).environment(vault.model)
        )

        await vault.model.refreshSidebar()
        let ideasBefore = vault.model.counts.ideas
        await vault.model.createObject(of: .idea)
        let newID = try #require(vault.model.selectedObjectID)
        await snapshot(
            "new-idea",
            size: CGSize(width: 820, height: 560),
            content: ObjectDetailView(objectID: newID, client: client).environment(vault.model)
        )
        await vault.model.refreshSidebar()
        #expect(vault.model.counts.ideas == ideasBefore)
    }

    @Test
    func theSmallestWindowLeavesRoomToWrite() async throws {
        let vault = try await SampleVault.make()
        defer {
            vault.remove()
        }
        vault.model.selection = .objects(.concept)
        vault.model.selectedObjectID = vault.conceptID
        for (name, size) in [("narrow", CGSize(width: 900, height: 600)), ("default", CGSize(width: 1360, height: 860))] {
            let window = SnapshotWindow(
                size: size,
                appearance: .darkAqua,
                content: RootView()
                    .environment(vault.model)
                    .environment(UpdateModel(defaults: Self.defaults))
            )
            await window.settle()
            #expect(window.isConcealedAwayFromTheMainScreen)
            window.write(named: "cards-window-\(name)")
            window.close()
        }
    }

    @Test
    @MainActor
    func theLinkListShowsHowTheNewLinkWillRelate() async {
        let model = LinkCompletionModel()
        model.items = [
            LinkSuggestion(id: "1", title: "Entropy", linkTarget: "Entropy", objectType: .concept),
            LinkSuggestion(id: "2", title: "Mode Collapse", linkTarget: "Directions/Mode Collapse", objectType: .direction),
        ]
        model.hasResults = true
        model.offersRelations = true
        model.relation = .supports
        await snapshot(
            "link-list",
            size: CGSize(width: LinkCompletionPopup.width, height: 2 * LinkCompletionPopup.rowHeight + 10 + LinkCompletionPopup.footerHeight + 28),
            content: LinkSuggestionList(model: model) { _ in }
        )
    }
}
