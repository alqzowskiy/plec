import AppKit
import Foundation
import PlecCore
import SwiftUI
import Testing

@testable import Plec

@MainActor
@Suite(.serialized)
struct NavigationTests {
    private let papers = NavigationLocation(selection: .objects(.paper))
    private let paper = NavigationLocation(selection: .objects(.paper), objectID: "paper")
    private let concept = NavigationLocation(selection: .objects(.paper), objectID: "concept")
    private let board = NavigationLocation(selection: .board("Pipeline.canvas"))

    private func eventually(_ what: String, _ condition: () -> Bool) async {
        for _ in 0..<300 {
            if condition() {
                return
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("timed out waiting for \(what)")
    }

    @Test
    func historyStepsBackAndForwardOverVisitedLocations() {
        var history = NavigationHistory()
        history.reset(to: .home)
        history.visit(papers)
        history.visit(paper)
        #expect(history.goBack() == papers)
        #expect(history.goBack() == .home)
        #expect(history.goBack() == nil)
        #expect(history.current == .home)
        #expect(history.goForward() == papers)
        #expect(history.canGoForward)
        history.visit(board)
        #expect(!history.canGoForward)
        #expect(history.back == [.home, papers])
    }

    @Test
    func revisitingTheShownLocationAddsNoEntry() {
        var history = NavigationHistory()
        history.reset(to: .home)
        let added = history.visit(.home)
        #expect(!added)
        #expect(!history.canGoBack)
    }

    @Test
    func historyKeepsALimitedNumberOfEntries() {
        var history = NavigationHistory()
        history.reset(to: .home)
        for index in 0...NavigationHistory.limit + 10 {
            history.visit(NavigationLocation(selection: .objects(.idea), objectID: "idea-\(index)"))
        }
        #expect(history.back.count == NavigationHistory.limit)
    }

    @Test
    func forgottenLocationsLeaveTheHistoryWithoutRepeats() {
        var history = NavigationHistory()
        history.reset(to: .home)
        history.visit(papers)
        history.visit(paper)
        history.visit(papers)
        history.visit(concept)
        history.forget { $0.objectID == "paper" }
        #expect(history.back == [.home, papers])
        #expect(history.current == concept)
        history.forget { $0.objectID == "concept" }
        #expect(history.current == nil)
        history.visit(papers)
        #expect(history.back == [.home])
        #expect(history.current == papers)
    }

    @Test
    func boardsHomeAndTrashIgnoreTheSelectedObject() {
        #expect(NavigationLocation(selection: .board("Pipeline.canvas"), objectID: "paper") == board)
        #expect(NavigationLocation(selection: .home, objectID: "paper") == .home)
        #expect(NavigationLocation(selection: .trash, objectID: "paper").objectID == nil)
        #expect(NavigationLocation(selection: .tag("ml"), objectID: "paper").objectID == "paper")
    }

    @Test
    func followingALinkKeepsTheListAndBackReturnsToIt() async throws {
        let vault = try await SampleVault.make()
        defer {
            vault.remove()
        }
        let model = vault.model
        #expect(!model.canGoBack)
        await model.open(objectID: vault.paperID)
        model.commitPendingLocation()
        #expect(model.selection == .objects(.paper))
        #expect(model.selectedObjectID == vault.paperID)
        await model.openLink(target: "Semantic diversity")
        model.commitPendingLocation()
        #expect(model.selection == .objects(.paper))
        #expect(model.selectedObjectID == vault.conceptID)
        #expect(model.canGoBack)
        #expect(!model.canGoForward)

        model.goBack()
        #expect(model.selection == .objects(.paper))
        #expect(model.selectedObjectID == vault.paperID)
        #expect(model.canGoForward)
        model.goBack()
        #expect(model.selection == .home)
        #expect(model.selectedObjectID == nil)
        #expect(!model.canGoBack)

        model.goForward()
        model.goForward()
        #expect(model.selection == .objects(.paper))
        #expect(model.selectedObjectID == vault.conceptID)
        #expect(!model.canGoForward)
    }

    @Test
    func openingFromABoardShowsTheObjectInItsOwnListAndBackReturnsToTheBoard() async throws {
        let vault = try await SampleVault.make()
        defer {
            vault.remove()
        }
        let model = vault.model
        let boardPath = try #require(model.boards.first { $0.name == "Pipeline" }?.path)
        model.selection = .board(boardPath)
        model.commitPendingLocation()
        await model.open(objectID: vault.ideaID)
        model.commitPendingLocation()
        #expect(model.selection == .objects(.idea))
        #expect(model.selectedObjectID == vault.ideaID)
        model.goBack()
        #expect(model.selection == .board(boardPath))
        #expect(model.selectedObjectID == nil)
    }

    @Test
    func switchingListsGoesBackToTheObjectThatWasShown() async throws {
        let vault = try await SampleVault.make()
        defer {
            vault.remove()
        }
        let model = vault.model
        await model.open(objectID: vault.conceptID)
        model.commitPendingLocation()
        model.select(type: .idea)
        model.goBack()
        #expect(model.selection == .objects(.concept))
        #expect(model.selectedObjectID == vault.conceptID)
        model.goBack()
        #expect(model.selection == .home)
    }

    @Test
    func aTrashedObjectDropsOutOfTheHistory() async throws {
        let vault = try await SampleVault.make()
        defer {
            vault.remove()
        }
        let model = vault.model
        await model.open(objectID: vault.paperID)
        model.commitPendingLocation()
        await model.openLink(target: "Semantic diversity")
        model.commitPendingLocation()
        await model.open(objectID: vault.ideaID)
        model.commitPendingLocation()
        model.goBack()
        #expect(model.selectedObjectID == vault.conceptID)
        await model.trashObject(id: vault.conceptID)
        await eventually("the removal of the trashed concept to arrive") {
            !model.recentItems.contains(.object(vault.conceptID))
        }
        #expect(!(model.history.back + model.history.forward).contains { $0.objectID == vault.conceptID })
        model.goBack()
        #expect(model.selectedObjectID == vault.paperID)
        #expect(model.history.forward == [NavigationLocation(selection: .objects(.paper))])
        #expect(model.history.back == [.home])
    }

    @Test
    func recentItemsMoveToTheFrontWithoutRepeats() {
        var items: [RecentItem] = []
        items = RecentItem.adding(.object("a"), to: items)
        items = RecentItem.adding(.board("Pipeline.canvas"), to: items)
        items = RecentItem.adding(.object("a"), to: items)
        #expect(items == [.object("a"), .board("Pipeline.canvas")])
        for index in 0..<RecentItem.limit + 3 {
            items = RecentItem.adding(.object("other-\(index)"), to: items)
        }
        #expect(items.count == RecentItem.limit)
        #expect(items.map(\.storedValue).compactMap(RecentItem.init(storedValue:)) == items)
        #expect(RecentItem(storedValue: "unknown") == nil)
        #expect(RecentItem(.home) == nil)
        #expect(RecentItem(paper) == .object("paper"))
        #expect(RecentItem(board) == .board("Pipeline.canvas"))
    }

    @Test
    func quickOpenListsRecentItemsFirstWithoutRepeats() {
        let recent: [QuickOpenResult] = [
            .board(path: "Pipeline.canvas", name: "Pipeline"),
            .object(id: "a", type: .idea, title: "A", detail: ""),
        ]
        let found: [QuickOpenResult] = [
            .object(id: "c", type: .concept, title: "C", detail: ""),
            .object(id: "a", type: .idea, title: "A", detail: "a snippet"),
            .board(path: "Pipeline.canvas", name: "Pipeline"),
        ]
        let results = QuickOpenSearch.results(recent: recent, found: found)
        #expect(results.map(\.id) == ["board:Pipeline.canvas", "object:a", "object:c"])
    }

    @Test
    func quickOpenOffersToCreateWhatNothingMatchesExactly() {
        let found: [QuickOpenResult] = [
            .object(id: "a", type: .concept, title: "Attention heads", detail: ""),
            .board(path: "Pipeline.canvas", name: "Pipeline"),
        ]
        let created = QuickOpenSearch.results(query: " Attention ", recent: [], found: found)
        #expect(created.count == 2 + TypeCatalog.research.newItemKinds.count)
        #expect(created.suffix(5).map(\.id) == [
            "create:paper:Attention",
            "create:concept:Attention",
            "create:idea:Attention",
            "create:direction:Attention",
            "create:board:Attention",
        ])
        #expect(QuickOpenSearch.results(query: "attention HEADS", recent: [], found: found).count == 2)
        #expect(QuickOpenSearch.results(query: "pipeline", recent: [], found: found).count == 2)
        #expect(QuickOpenSearch.results(query: "  ", recent: [], found: found).count == 2)
        #expect(QuickOpenSearch.results(query: "Néw", recent: [], found: []).count == TypeCatalog.research.newItemKinds.count)
    }

    @Test
    func creatingFromQuickOpenUsesTheTypedName() async throws {
        let vault = try await SampleVault.make()
        defer {
            vault.remove()
        }
        let model = vault.model
        await model.create(.object(.idea), named: "Measure rare strategies")
        #expect(model.selection == .objects(.idea))
        let ideaID = try #require(model.selectedObjectID)
        let client = try #require(model.client)
        let idea = try await client.perform { try $0.getObject(id: ideaID) }
        #expect(idea.title == "Measure rare strategies")

        await model.create(.board, named: "Reading plan")
        let board = try #require(model.boards.first { $0.name == "Reading plan" })
        #expect(model.selection == .board(board.path))
    }

    @Test
    func theFilterFieldSaysWhichListItFilters() throws {
        #expect(FilterBar.prompt(for: .objects(.concept)) == String(localized: "Filter Concepts"))
        #expect(FilterBar.prompt(for: .objects(.concept)) != FilterBar.prompt(for: .objects(.paper)))
        #expect(FilterBar.prompt(for: .tag("ml")).hasSuffix("#ml"))
        let path = try #require(Bundle.main.path(forResource: "ru", ofType: "lproj"))
        let russian = try #require(Bundle(path: path))
        #expect(russian.localizedString(forKey: "Filter Concepts", value: nil, table: nil) == "Фильтр понятий")
        #expect(russian.localizedString(forKey: "Filter #%@", value: nil, table: nil) == "Фильтр #%@")
    }

    @Test
    func newOnHomeAsksWhatToCreateInsteadOfAddingAPaper() async throws {
        let vault = try await SampleVault.make()
        defer {
            vault.remove()
        }
        let model = vault.model
        let papers = model.counts.papers
        await model.createItemForCurrentSection()
        #expect(model.isNewItemChooserPresented)
        await model.refreshSidebar()
        #expect(model.counts.papers == papers)
        #expect(model.selection == .home)

        model.isNewItemChooserPresented = false
        model.select(type: .idea)
        await model.createItemForCurrentSection()
        #expect(!model.isNewItemChooserPresented)
        #expect(model.selection == .objects(.idea))
        #expect(model.selectedObjectID != nil)

        let window = SnapshotWindow(
            size: CGSize(width: 380, height: 300),
            appearance: .darkAqua,
            content: NewItemSheet().environment(model)
        )
        await window.settle(.milliseconds(500))
        #expect(window.isConcealedAwayFromTheMainScreen)
        window.write(named: "new-item-dark")
        window.close()
    }

    @Test
    func aListWithNothingSelectedShowsWhatToDoNext() async throws {
        let vault = try await SampleVault.make()
        defer {
            vault.remove()
        }
        let model = vault.model
        model.select(type: .concept)
        #expect(model.selectedObjectID == nil)
        for (name, selection) in [("placeholder-concepts", SidebarSelection.objects(.concept)), ("placeholder-tag", .tag("metrics"))] {
            model.selection = selection
            let window = SnapshotWindow(
                size: CGSize(width: 640, height: 480),
                appearance: .darkAqua,
                content: DetailColumn().environment(model)
            )
            await window.settle(.milliseconds(400))
            #expect(window.isConcealedAwayFromTheMainScreen)
            window.write(named: name)
            window.close()
        }
    }

    @Test
    func eachSpaceKeepsItsOwnRecentItemsNewestFirst() async throws {
        let vault = try await SampleVault.make()
        let other = FileManager.default.temporaryDirectory
            .appending(path: "plec-other-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let model = AppModel(navigationMemory: NavigationMemory(defaults: nil))
        defer {
            close(model)
            vault.remove()
            try? FileManager.default.removeItem(at: other)
        }
        await model.openVault(at: vault.root.path(percentEncoded: false))
        let boardPath = try #require(model.boards.first { $0.name == "Pipeline" }?.path)
        await model.open(objectID: vault.paperID)
        model.commitPendingLocation()
        model.selection = .board(boardPath)
        model.commitPendingLocation()
        await model.open(objectID: vault.conceptID)
        model.commitPendingLocation()
        let expected: [RecentItem] = [.object(vault.conceptID), .board(boardPath), .object(vault.paperID)]
        #expect(model.recentItems == expected)
        let recent = await model.recentResults(limit: 8)
        #expect(recent.map(\.id) == ["object:\(vault.conceptID)", "board:\(boardPath)", "object:\(vault.paperID)"])

        await model.openVault(at: other.path(percentEncoded: false))
        #expect(model.recentItems.isEmpty)
        await model.openVault(at: vault.root.path(percentEncoded: false))
        #expect(model.recentItems == expected)
    }

    @Test
    func locationsSurviveBeingStored() {
        let locations = [
            NavigationLocation.home,
            papers,
            paper,
            board,
            NavigationLocation(selection: .tag("ml"), objectID: "paper"),
            NavigationLocation(selection: .activity),
            NavigationLocation(selection: .trash),
        ]
        for location in locations {
            #expect(NavigationLocation(storedValue: location.storedValue) == location)
        }
        #expect(NavigationLocation(storedValue: ["view": "objects", "type": "poem"]) == nil)
        #expect(NavigationLocation(storedValue: [:]) == nil)
    }

    @Test
    func eachSpaceReopensWhereYouLeftIt() async throws {
        let vault = try await SampleVault.make()
        let other = FileManager.default.temporaryDirectory
            .appending(path: "plec-other-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let memory = NavigationMemory(defaults: nil)
        let model = AppModel(navigationMemory: memory)
        let reopened = AppModel(navigationMemory: memory)
        defer {
            close(model)
            close(reopened)
            vault.remove()
            try? FileManager.default.removeItem(at: other)
        }
        let root = vault.root.path(percentEncoded: false)
        await model.openVault(at: root)
        #expect(model.selection == .home)
        await model.open(objectID: vault.conceptID)
        model.commitPendingLocation()
        await model.openVault(at: other.path(percentEncoded: false))
        #expect(model.selection == .home)
        model.select(type: .idea)
        model.commitPendingLocation()

        await model.openVault(at: root)
        #expect(model.selection == .objects(.concept))
        #expect(model.selectedObjectID == vault.conceptID)
        #expect(!model.canGoBack)
        await model.openVault(at: other.path(percentEncoded: false))
        #expect(model.selection == .objects(.idea))
        #expect(model.selectedObjectID == nil)

        await reopened.openVault(at: root)
        #expect(reopened.selection == .objects(.concept))
        #expect(reopened.selectedObjectID == vault.conceptID)
    }

    @Test
    func aSpaceWhoseLastObjectIsGoneReopensAtHome() async throws {
        let vault = try await SampleVault.make()
        let other = FileManager.default.temporaryDirectory
            .appending(path: "plec-other-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let model = AppModel(navigationMemory: NavigationMemory(defaults: nil))
        defer {
            close(model)
            vault.remove()
            try? FileManager.default.removeItem(at: other)
        }
        let root = vault.root.path(percentEncoded: false)
        await model.openVault(at: root)
        await model.open(objectID: vault.ideaID)
        model.commitPendingLocation()
        await model.openVault(at: other.path(percentEncoded: false))
        let client = try #require(vault.model.client)
        let ideaID = vault.ideaID
        _ = try await client.perform { try $0.trashObject(id: ideaID) }

        await model.openVault(at: root)
        #expect(model.selection == .home)
        #expect(model.selectedObjectID == nil)
    }

    @Test
    func homeListsWhatYouOpenedAndOffersToCreate() async throws {
        let vault = try await SampleVault.make()
        defer {
            vault.remove()
        }
        let model = vault.model
        await model.open(objectID: vault.ideaID)
        model.commitPendingLocation()
        model.selection = .home
        model.commitPendingLocation()
        let opened = await model.recentResults(limit: 8)
        #expect(opened.map(\.id) == ["object:\(vault.ideaID)"])
        for (name, appearance) in [("home-panel-dark", NSAppearance.Name.darkAqua), ("home-panel-light", .aqua)] {
            let window = SnapshotWindow(
                size: CGSize(width: 320, height: 720),
                appearance: appearance,
                content: HomePanel().environment(model)
            )
            await window.settle(.milliseconds(600))
            #expect(window.isConcealedAwayFromTheMainScreen)
            window.write(named: name)
            window.close()
        }
    }

    private func close(_ model: AppModel) {
        model.sync.stopNow()
        model.client?.workspace.stopWatching()
        model.client?.workspace.unsubscribeAll()
    }
}
