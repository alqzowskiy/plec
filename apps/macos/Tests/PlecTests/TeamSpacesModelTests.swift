import Foundation
import PlecCore
import Testing

@testable import Plec

@Suite
struct TeamSpacesModelTests {
    private struct Fixture {
        let model: TeamSpacesModel
        let account: AccountModel
        let accountService: FakeSyncAccount
        let spaces: FakeSyncSpaces
    }

    private func fixture(signedIn: Bool = true) async -> Fixture {
        let accountService = FakeSyncAccount()
        let account = AccountModel(
            service: accountService,
            store: MemoryTokenStore(),
            opener: { _ in },
            makeState: { "state-1" }
        )
        if signedIn {
            account.signIn()
            await account.handle(url: URL(string: "plec://auth?code=good-code&state=state-1")!)
        }
        let spaces = FakeSyncSpaces()
        let model = TeamSpacesModel(account: account, clientID: "client-1", service: { spaces })
        return Fixture(model: model, account: account, accountService: accountService, spaces: spaces)
    }

    private func scratchWorkspace() throws -> Workspace {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "plec-team-share-\(UUID().uuidString)", directoryHint: .isDirectory)
        return try Workspace.open(
            path: folder.path(percentEncoded: false),
            language: .english,
            seedsStarterData: false
        )
    }

    @Test
    func spacesAlreadyOnThisMacAreNotListed() async {
        let fixture = await fixture()
        fixture.spaces.setListed([TeamFixtures.thesis, TeamFixtures.reader])
        await fixture.model.refresh(localSpaceIDs: [TeamFixtures.thesis.id])
        #expect(fixture.model.spaces == [TeamFixtures.thesis, TeamFixtures.reader])
        #expect(fixture.model.available == [TeamFixtures.reader])
        #expect(fixture.spaces.calls == ["list:access-1"])
    }

    @Test
    func listingNeedsASignedInAccount() async {
        let fixture = await fixture(signedIn: false)
        fixture.spaces.setListed([TeamFixtures.thesis])
        await fixture.model.refresh(localSpaceIDs: [])
        #expect(fixture.model.available.isEmpty)
        #expect(fixture.spaces.calls.isEmpty)
    }

    @Test
    func listingRetriesWithARefreshedToken() async {
        let fixture = await fixture()
        fixture.spaces.setListed([TeamFixtures.reader])
        fixture.spaces.acceptOnly("access-2")
        await fixture.model.refresh(localSpaceIDs: [])
        #expect(fixture.model.available == [TeamFixtures.reader])
        #expect(fixture.spaces.calls == ["list:access-1", "list:access-2"])
        #expect(fixture.accountService.calls("refresh") == ["refresh:refresh-1"])
    }

    @Test
    func aFailedListKeepsTheLastSpacesAndSaysWhy() async {
        let fixture = await fixture()
        fixture.spaces.setListed([TeamFixtures.reader])
        await fixture.model.refresh(localSpaceIDs: [])
        fixture.spaces.failList(with: .Network(message: "offline"))
        await fixture.model.refresh(localSpaceIDs: [])
        #expect(fixture.model.available == [TeamFixtures.reader])
        #expect(fixture.model.listProblem == TeamStrings.offline)
    }

    @Test
    func sharingReportsProgressAndMarksTheSpaceAsLocal() async throws {
        let fixture = await fixture()
        let workspace = try scratchWorkspace()
        fixture.spaces.setListed([TeamFixtures.thesis])
        await fixture.model.refresh(localSpaceIDs: [])
        fixture.spaces.setShareSteps([
            (.preparing, 0, 0),
            (.sendingDocuments, 0, 4),
            (.sendingDocuments, 4, 4),
            (.finishing, 4, 4),
        ])
        fixture.spaces.setShared(TeamFixtures.thesis)
        let shared = await fixture.model.share(workspace: workspace, team: TeamFixtures.lab, name: "Thesis")
        #expect(shared == TeamFixtures.thesis)
        #expect(fixture.model.sharing == .finished)
        #expect(fixture.model.available.isEmpty)
        let request = try #require(fixture.spaces.lastShare)
        #expect(request.orgID == TeamFixtures.lab.id)
        #expect(request.name == "Thesis")
        #expect(request.user.userId == TeamFixtures.ada.id)
        #expect(request.user.clientId == "client-1")
        #expect(request.user.color == MemberColor.hex(for: TeamFixtures.ada.id))
    }

    @Test
    func aFailedShareShowsTheProblem() async throws {
        let fixture = await fixture()
        fixture.spaces.failShare(with: .Rejected(message: "Your account is not a member of this team"))
        let shared = await fixture.model.share(
            workspace: try scratchWorkspace(),
            team: TeamFixtures.lab,
            name: "Thesis"
        )
        #expect(shared == nil)
        #expect(fixture.model.sharing == .failed("Your account is not a member of this team"))
        fixture.model.resetSharing()
        #expect(fixture.model.sharing == .idle)
    }

    @Test
    func cancellingAShareStopsItWithoutAnError() async throws {
        let fixture = await fixture()
        let workspace = try scratchWorkspace()
        fixture.spaces.waitForCancel()
        let sharing = Task {
            await fixture.model.share(workspace: workspace, team: TeamFixtures.lab, name: "Thesis")
        }
        await waitFor("the share to start") { fixture.spaces.lastShare != nil }
        #expect(fixture.model.sharing.isWorking)
        fixture.model.cancelSharing()
        #expect(fixture.model.sharing == .cancelling)
        #expect(fixture.model.sharing.isWorking)
        #expect(await sharing.value == nil)
        #expect(fixture.model.sharing == .cancelled)
        #expect(!fixture.model.sharing.isWorking)
    }

    @Test
    func cancellingAJoinStopsItWithoutAnError() async {
        let fixture = await fixture()
        fixture.spaces.waitForCancel()
        let joining = Task { await fixture.model.join(TeamFixtures.reader, into: "/tmp/plec-cancelled-join") }
        await waitFor("the join to start") { fixture.spaces.calls.contains { $0.hasPrefix("join:") } }
        fixture.model.cancelJoining()
        #expect(fixture.model.joining == .cancelling)
        #expect(await joining.value == nil)
        #expect(fixture.model.joining == .cancelled)
    }

    @Test
    func cancellingWhenNothingRunsChangesNothing() async {
        let fixture = await fixture()
        fixture.model.cancelSharing()
        fixture.model.cancelJoining()
        #expect(fixture.model.sharing == .idle)
        #expect(fixture.model.joining == .idle)
    }

    @Test
    func joiningReturnsTheFolderAndHidesTheSpace() async {
        let fixture = await fixture()
        fixture.spaces.setListed([TeamFixtures.thesis, TeamFixtures.reader])
        await fixture.model.refresh(localSpaceIDs: [])
        fixture.spaces.setJoinedFolder("/tmp/Plec Spaces/Reader")
        let folder = await fixture.model.join(TeamFixtures.reader, into: "/tmp/Plec Spaces/Reader")
        #expect(folder == "/tmp/Plec Spaces/Reader")
        #expect(fixture.model.joining == .finished)
        #expect(fixture.model.available == [TeamFixtures.thesis])
        #expect(fixture.spaces.calls.last == "join:\(TeamFixtures.reader.id):/tmp/Plec Spaces/Reader")
    }

    @Test
    func aFailedJoinShowsTheProblem() async {
        let fixture = await fixture()
        fixture.spaces.failJoin(with: .InvalidArgument(message: "Choose an empty folder for the team space"))
        let folder = await fixture.model.join(TeamFixtures.reader, into: "/tmp/full")
        #expect(folder == nil)
        #expect(fixture.model.joining == .failed("Choose an empty folder for the team space"))
    }

    @Test
    func signingOutForgetsTheListedSpaces() async {
        let fixture = await fixture()
        fixture.spaces.setListed([TeamFixtures.reader])
        await fixture.model.refresh(localSpaceIDs: [])
        await fixture.account.signOut()
        fixture.model.clear()
        #expect(fixture.model.available.isEmpty)
    }

    @Test
    func progressFromTheCoreIsPassedOn() {
        let box = ProgressBox()
        let relay = ProgressRelay { box.append($0) }
        relay.progress(phase: .sendingDocuments, completed: 2, total: 8)
        #expect(box.values == [TransferProgress(phase: .sendingDocuments, completed: 2, total: 8)])
        #expect(!relay.isCancelled())
        relay.cancel()
        #expect(relay.isCancelled())
    }

    @Test
    func progressReadsAsAFractionAndASentence() {
        let unknown = TransferProgress(phase: .receivingDocuments, completed: 3, total: 0)
        #expect(unknown.fraction == nil)
        let half = TransferProgress(phase: .sendingDocuments, completed: 5, total: 10)
        #expect(half.fraction == 0.5)
        let over = TransferProgress(phase: .receivingDocuments, completed: 12, total: 10)
        #expect(over.fraction == 1)
        for phase in [SyncPhase.preparing, .uploadingAttachments, .sendingDocuments, .receivingDocuments, .finishing] {
            #expect(!TransferProgress(phase: phase, completed: 1, total: 2).label.isEmpty)
        }
    }
}
