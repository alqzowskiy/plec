import Foundation
import PlecCore
import Testing

@testable import Plec

@MainActor
@Suite(.serialized)
struct AppModelSharingTests {
    private struct Fixture {
        let model: AppModel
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
        let account = AccountModel(
            service: FakeSyncAccount(),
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
        return Fixture(model: model, spaces: spaces, starter: starter, parent: parent)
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
}
