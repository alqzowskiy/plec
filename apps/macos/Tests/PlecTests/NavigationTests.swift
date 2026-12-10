import Foundation
import PlecCore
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
        await eventually("the trashed concept to leave the history") {
            !(model.history.back + model.history.forward).contains { $0.objectID == vault.conceptID }
        }
        model.goBack()
        #expect(model.selectedObjectID == vault.paperID)
        #expect(model.history.forward == [NavigationLocation(selection: .objects(.paper))])
        #expect(model.history.back == [.home])
    }
}
