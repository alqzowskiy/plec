import Foundation
import PlecCore
import Testing

@testable import Plec

@MainActor
@Suite(.serialized)
struct AppModelSharingTests {
    private struct Fixture {
        let model: AppModel
        let accountService: FakeSyncAccount
        let spaces: FakeSyncSpaces
        let starter: FakeSessionStarter
        let parent: URL

        func folder(_ name: String) throws -> String {
            let url = parent.appending(path: name, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url.path(percentEncoded: false)
        }

        func close() {
            model.sync.stopNow()
            model.client?.workspace.stopWatching()
            model.client?.workspace.unsubscribeAll()
            try? FileManager.default.removeItem(at: parent)
        }
    }

    private func fixture() async -> Fixture {
        let accountService = FakeSyncAccount()
        let account = AccountModel(
            service: accountService,
            store: MemoryTokenStore(),
            opener: { _ in },
            makeState: { "state-1" }
        )
        account.signIn()
        await account.handle(url: URL(string: "plec://auth?code=good-code&state=state-1")!)
        let spaces = FakeSyncSpaces()
        let teamSpaces = TeamSpacesModel(account: account, clientID: "client-1", service: { spaces })
        let starter = FakeSessionStarter()
        let sync = SyncSessionModel(
            account: account,
            teamSpaces: teamSpaces,
            starter: { try starter.start(workspace: $0, clientID: $1, user: $2, tokens: $3, observer: $4) }
        )
        let model = AppModel(account: account, teamSpaces: teamSpaces, sync: sync)
        let parent = FileManager.default.temporaryDirectory
            .appending(path: "plec-app-share-\(UUID().uuidString)", directoryHint: .isDirectory)
        return Fixture(model: model, accountService: accountService, spaces: spaces, starter: starter, parent: parent)
    }

    @Test
    func aSuccessfulShareStartsTheSessionOnTheSharedSpace() async throws {
        let fixture = await fixture()
        defer {
            fixture.close()
        }
        await fixture.model.openVault(at: try fixture.folder("Thesis"))
        fixture.spaces.linkWhenSharing()
        let shared = await fixture.model.shareCurrentSpace(with: TeamFixtures.lab)
        #expect(shared)
        #expect(fixture.model.spaceLink?.spaceId == TeamFixtures.thesis.id)
        #expect(fixture.starter.log == ["start"])
        #expect(fixture.model.sync.link?.spaceId == TeamFixtures.thesis.id)
    }

    @Test
    func aFailedShareStartsNoSession() async throws {
        let fixture = await fixture()
        defer {
            fixture.close()
        }
        await fixture.model.openVault(at: try fixture.folder("Thesis"))
        fixture.spaces.linkWhenSharing()
        fixture.spaces.failShare(with: .Rejected(message: "This space was not found on the server"))
        let shared = await fixture.model.shareCurrentSpace(with: TeamFixtures.lab)
        #expect(!shared)
        #expect(fixture.starter.log.isEmpty)
        #expect(fixture.model.sync.link == nil)
        #expect(fixture.model.teamSpaces.sharing == .failed("This space was not found on the server"))
    }

    @Test
    func aShareThatFinishesAfterASpaceSwitchLeavesTheOtherSpaceAlone() async throws {
        let fixture = await fixture()
        defer {
            fixture.close()
        }
        let first = try fixture.folder("First")
        let second = try fixture.folder("Second")
        try TeamFixtures.writeLink(into: second, spaceID: "space-second")
        await fixture.model.openVault(at: first)
        #expect(fixture.starter.log.isEmpty)
        fixture.spaces.holdShares()
        let sharing = Task { await fixture.model.shareCurrentSpace(with: TeamFixtures.lab) }
        await waitFor("the share to start") { fixture.spaces.calls.contains { $0.hasPrefix("share:") } }
        await fixture.model.openVault(at: second)
        #expect(fixture.starter.log == ["start"])
        fixture.spaces.releaseShares()
        #expect(await sharing.value)
        #expect(fixture.starter.log == ["start"])
        #expect(fixture.model.spaceLink?.spaceId == "space-second")
        #expect(fixture.model.sync.link?.spaceId == "space-second")
    }

    @Test
    func sharingWithANewTeamCreatesItInvitesAndShares() async throws {
        let fixture = await fixture()
        defer {
            fixture.close()
        }
        await fixture.model.openVault(at: try fixture.folder("Thesis"))
        fixture.spaces.linkWhenSharing()
        let attempt = await fixture.model.shareCurrentSpace(to: .newTeam("Thesis"), inviting: "Bob@example.com")
        #expect(attempt.shared)
        #expect(attempt.team?.name == "Thesis")
        #expect(fixture.accountService.calls("createTeam") == ["createTeam:Thesis"])
        #expect(fixture.accountService.calls("invite:") == ["invite:org_new_1:bob@example.com:org:member"])
        #expect(fixture.spaces.lastShare?.orgID == "org_new_1")
        #expect(fixture.model.account.teams.map(\.id).contains("org_new_1"))
        #expect(fixture.starter.log == ["start"])
    }

    @Test
    func aBadAddressStopsSharingBeforeAnythingIsCreated() async throws {
        let fixture = await fixture()
        defer {
            fixture.close()
        }
        await fixture.model.openVault(at: try fixture.folder("Thesis"))
        let attempt = await fixture.model.shareCurrentSpace(to: .newTeam("Thesis"), inviting: "bob@")
        #expect(attempt == AppModel.ShareAttempt(team: nil, shared: false))
        #expect(fixture.accountService.calls("createTeam").isEmpty)
        #expect(!fixture.spaces.calls.contains { $0.hasPrefix("share:") })
        #expect(fixture.model.teamSpaces.sharing == .failed(TeamStrings.notAnAddress("bob@")))
    }

    @Test
    func aFailedInvitationKeepsTheNewTeamForTheNextTry() async throws {
        let fixture = await fixture()
        defer {
            fixture.close()
        }
        await fixture.model.openVault(at: try fixture.folder("Thesis"))
        let created = await fixture.model.teams.createTeam(named: "Lab two")
        fixture.accountService.failTeamCalls(with: .Refused(status: 422, message: "The team is full"))
        let attempt = await fixture.model.shareCurrentSpace(to: .existing(try #require(created)), inviting: "cy@example.com")
        #expect(attempt == AppModel.ShareAttempt(team: created, shared: false))
        #expect(!fixture.spaces.calls.contains { $0.hasPrefix("share:") })
        #expect(fixture.model.teamSpaces.sharing == .failed("The team is full"))
    }

    @Test
    func boardsAndOpenObjectsAreWhatIAmViewing() async throws {
        let fixture = await fixture()
        defer {
            fixture.close()
        }
        await fixture.model.openVault(at: try fixture.folder("Thesis"))
        fixture.spaces.linkWhenSharing()
        #expect(await fixture.model.shareCurrentSpace(with: TeamFixtures.lab))
        let session = try #require(fixture.starter.lastSession)
        fixture.model.selection = .board("Boards/Plan.canvas")
        fixture.model.selectedObjectID = "stale-object"
        fixture.model.selection = .objects(.idea)
        fixture.model.selectedObjectID = "o1"
        fixture.model.selection = .objects(.idea)
        fixture.model.selection = .home
        #expect(session.viewing == ["board:Boards/Plan.canvas", "stale-object", "o1", nil])
    }
}
