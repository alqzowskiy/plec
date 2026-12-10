import Foundation
import PlecCore
import Testing

@testable import Plec

@Suite
struct AccountModelTests {
    private struct Fixture {
        let model: AccountModel
        let service: FakeSyncAccount
        let store: MemoryTokenStore
        let opened: OpenedURLs
    }

    private func fixture(stored: StoredAccount? = nil) -> Fixture {
        let service = FakeSyncAccount()
        let store = MemoryTokenStore(stored)
        let opened = OpenedURLs()
        var counter = 0
        let model = AccountModel(
            service: service,
            store: store,
            opener: { opened.open($0) },
            makeState: {
                counter += 1
                return "state-\(counter)"
            }
        )
        return Fixture(model: model, service: service, store: store, opened: opened)
    }

    private func callback(code: String = "good-code", state: String) -> URL {
        URL(string: "plec://auth?code=\(code)&state=\(state)")!
    }

    private func signedIn() async -> Fixture {
        let fixture = fixture()
        fixture.model.signIn()
        await fixture.model.handle(url: callback(state: "state-1"))
        return fixture
    }

    @Test
    func signingInOpensTheBrowserWithAFreshState() {
        let fixture = fixture()
        fixture.model.signIn()
        #expect(fixture.model.state == .waitingForBrowser(state: "state-1"))
        #expect(fixture.opened.urls == [URL(string: "https://sync.example.test/app/signin?state=state-1")!])
        fixture.model.cancelSignIn()
        #expect(fixture.model.state == .signedOut)
    }

    @Test
    func aCallbackWithAnotherStateIsIgnoredAndTheSignInGoesOn() async {
        let fixture = fixture()
        fixture.model.signIn()
        let handled = await fixture.model.handle(url: callback(state: "forged"))
        #expect(handled)
        #expect(fixture.model.state == .waitingForBrowser(state: "state-1"))
        #expect(fixture.service.calls("exchange").isEmpty)
        #expect(fixture.store.saved == nil)
        await fixture.model.handle(url: callback(state: "state-1"))
        #expect(fixture.model.state == .signedIn(user: TeamFixtures.ada, teams: [TeamFixtures.lab]))
    }

    @Test
    func aCallbackWithoutACodeStopsTheSignIn() async {
        let fixture = fixture()
        fixture.model.signIn()
        await fixture.model.handle(url: callback(code: "", state: "state-1"))
        #expect(fixture.model.state == .error(TeamStrings.unexpectedCallback))
        #expect(fixture.service.calls("exchange").isEmpty)
    }

    @Test
    func cancellingDuringTheExchangeKeepsNoTokens() async {
        let fixture = fixture()
        fixture.service.hold("exchange")
        fixture.model.signIn()
        let handling = Task { await fixture.model.handle(url: callback(state: "state-1")) }
        await waitFor("the exchange to start") { fixture.service.calls("exchange").count == 1 }
        fixture.model.cancelSignIn()
        fixture.service.release("exchange")
        #expect(await handling.value)
        #expect(fixture.model.state == .signedOut)
        #expect(fixture.store.saved == nil)
        #expect(fixture.model.tokens.storedAccount == nil)
        #expect(fixture.model.tokens.currentAccessToken == nil)
        #expect(fixture.service.calls("signout") == ["signout:access-1"])
    }

    @Test
    func aFailedExchangeAfterCancellingLeavesTheAccountSignedOut() async {
        let fixture = fixture()
        fixture.service.hold("exchange")
        fixture.model.signIn()
        let handling = Task { await fixture.model.handle(url: callback(code: "expired", state: "state-1")) }
        await waitFor("the exchange to start") { fixture.service.calls("exchange").count == 1 }
        fixture.model.cancelSignIn()
        fixture.service.release("exchange")
        _ = await handling.value
        #expect(fixture.model.state == .signedOut)
    }

    @Test
    func aCallbackNobodyAskedForChangesNothing() async {
        let fixture = fixture()
        await fixture.model.handle(url: callback(state: "state-1"))
        #expect(fixture.model.state == .signedOut)
        #expect(fixture.service.calls.isEmpty)
        let other = await fixture.model.handle(url: URL(string: "plec://open?space=1")!)
        #expect(!other)
    }

    @Test
    func aSuccessfulExchangeStoresTheRefreshTokenAndSignsIn() async {
        let fixture = await signedIn()
        #expect(fixture.model.state == .signedIn(user: TeamFixtures.ada, teams: [TeamFixtures.lab]))
        #expect(fixture.service.calls == ["exchange:good-code", "me:access-1"])
        #expect(fixture.store.saved == TeamFixtures.storedAda())
        #expect(fixture.model.tokens.currentAccessToken == "access-1")
    }

    @Test
    func aFailedExchangeShowsTheProblemAndStoresNothing() async {
        let fixture = fixture()
        fixture.model.signIn()
        await fixture.model.handle(url: callback(code: "expired", state: "state-1"))
        #expect(fixture.model.state == .error("invalid code"))
        #expect(fixture.store.saved == nil)
    }

    @Test
    func anUnauthorizedCallIsRetriedOnceAfterARefresh() async throws {
        let fixture = await signedIn()
        fixture.service.expire("access-1")
        let service = fixture.service
        let me = try await fixture.model.authorized { try service.me(accessToken: $0) }
        #expect(me.user == TeamFixtures.ada)
        #expect(fixture.service.calls("refresh") == ["refresh:refresh-1"])
        #expect(fixture.service.calls("me").suffix(2) == ["me:access-1", "me:access-2"])
        #expect(fixture.store.saved?.refreshToken == "refresh-2")
        #expect(fixture.model.tokens.currentAccessToken == "access-2")
    }

    @Test
    func aRotatedTokenIsKeptWhenTheKeychainRefusesIt() throws {
        let service = FakeSyncAccount()
        let store = MemoryTokenStore(TeamFixtures.storedAda())
        let vault = TokenVault(service: service, store: store)
        _ = vault.restore()
        store.refuseSaves()
        #expect(try vault.refresh() == "access-2")
        #expect(vault.storedAccount?.refreshToken == "refresh-2")
        #expect(try vault.refresh() == "access-3")
        #expect(service.calls("refresh") == ["refresh:refresh-1", "refresh:refresh-2"])
    }

    @Test
    func aSignInTheKeychainRefusesLeavesNoTokensBehind() async {
        let fixture = fixture()
        fixture.store.refuseSaves()
        fixture.model.signIn()
        await fixture.model.handle(url: callback(state: "state-1"))
        #expect(!fixture.model.isSignedIn)
        #expect(fixture.model.tokens.currentAccessToken == nil)
        #expect(fixture.model.tokens.storedAccount == nil)
    }

    @Test
    func aRefusedRefreshForgetsTheAccount() async {
        let fixture = await signedIn()
        fixture.service.expire("access-1")
        fixture.service.refuseRefresh()
        await fixture.model.refreshProfile()
        #expect(fixture.model.state == .error(TeamStrings.signInAgain))
        #expect(fixture.store.saved == nil)
        #expect(fixture.model.tokens.currentAccessToken == nil)
    }

    @Test
    func signingOutRevokesTheSessionAndForgetsTheToken() async {
        let fixture = await signedIn()
        var changes: [Bool] = []
        fixture.model.signInChanged = { changes.append($0) }
        await fixture.model.signOut()
        #expect(fixture.model.state == .signedOut)
        #expect(fixture.service.calls("signout") == ["signout:access-1"])
        #expect(fixture.store.saved == nil)
        #expect(fixture.model.tokens.currentAccessToken == nil)
        #expect(changes == [false])
    }

    @Test
    func restoringUsesTheStoredAccountAndRefreshesTheTeams() async {
        let fixture = fixture(stored: TeamFixtures.storedAda())
        fixture.service.setTeams([TeamFixtures.lab, TeamFixtures.reading])
        var changes: [Bool] = []
        fixture.model.signInChanged = { changes.append($0) }
        await fixture.model.restore()
        #expect(fixture.model.state == .signedIn(user: TeamFixtures.ada, teams: [TeamFixtures.lab, TeamFixtures.reading]))
        #expect(fixture.service.calls == ["refresh:refresh-1", "me:access-2"])
        #expect(fixture.store.saved?.refreshToken == "refresh-2")
        #expect(fixture.store.saved?.teams.count == 2)
        #expect(changes == [true])
    }

    @Test
    func restoringWithoutAStoredAccountStaysSignedOut() async {
        let fixture = fixture()
        await fixture.model.restore()
        #expect(fixture.model.state == .signedOut)
        #expect(fixture.service.calls.isEmpty)
    }

    @Test
    func signingOutDuringARefreshDoesNotBringTheAccountBack() async {
        let service = FakeSyncAccount()
        service.hold("refresh")
        let store = MemoryTokenStore(TeamFixtures.storedAda())
        let vault = TokenVault(service: service, store: store)
        _ = vault.restore()
        let refreshing = Task.detached { try vault.refresh() }
        await waitFor("the refresh to reach the server") { service.calls("refresh").count == 1 }
        vault.clear()
        service.release("refresh")
        await #expect(throws: SyncFailure.self) { try await refreshing.value }
        #expect(vault.storedAccount == nil)
        #expect(vault.currentAccessToken == nil)
        #expect(store.saved == nil)
    }

    @Test
    func aStaleRefusedRefreshLeavesANewSignInAlone() async throws {
        let service = FakeSyncAccount()
        service.hold("refresh")
        service.refuseRefresh()
        let store = MemoryTokenStore(TeamFixtures.storedAda())
        let vault = TokenVault(service: service, store: store)
        _ = vault.restore()
        let revocations = CallCount()
        vault.onRevoked { revocations.add() }
        let refreshing = Task.detached { try vault.refresh() }
        await waitFor("the refresh to reach the server") { service.calls("refresh").count == 1 }
        vault.clear()
        let fresh = TokensRecord(accessToken: "access-9", refreshToken: "refresh-9", user: TeamFixtures.ada)
        try vault.adopt(fresh, teams: [TeamFixtures.lab])
        service.release("refresh")
        await #expect(throws: SyncFailure.self) { try await refreshing.value }
        #expect(vault.currentAccessToken == "access-9")
        #expect(vault.storedAccount?.refreshToken == "refresh-9")
        #expect(store.saved?.refreshToken == "refresh-9")
        #expect(revocations.count == 0)
    }

    @Test
    func concurrentRefreshesSendOneRequest() async throws {
        let service = FakeSyncAccount()
        service.hold("refresh")
        let vault = TokenVault(service: service, store: MemoryTokenStore(TeamFixtures.storedAda()))
        _ = vault.restore()
        let started = CallCount()
        let refreshes = (0..<4).map { _ in
            Task {
                try await onOwnThread { () throws -> String in
                    started.add()
                    return try vault.refresh()
                }
            }
        }
        await waitFor("all four refreshes to start") {
            started.count == 4 && service.calls("refresh").count == 1
        }
        try? await Task.sleep(for: .milliseconds(200))
        service.release("refresh")
        var tokens: [String] = []
        for refresh in refreshes {
            tokens.append(try await refresh.value)
        }
        #expect(service.calls("refresh") == ["refresh:refresh-1"])
        #expect(Set(tokens) == ["access-2"])
    }

    @Test
    func theCallbackURLIsParsed() {
        let parsed = SignInCallback(url: URL(string: "plec://auth?code=abc&state=xyz")!)
        #expect(parsed?.code == "abc")
        #expect(parsed?.state == "xyz")
        #expect(SignInCallback(url: URL(string: "https://sync.plec.dev/auth?code=abc")!) == nil)
        #expect(KeychainTokenStore.service == "io.github.alqzowskiy.plura.sync")
    }

    @Test
    func membersGetStableInitialsAndColors() {
        #expect(MemberColor.initials(of: "Ada Lovelace") == "AL")
        #expect(MemberColor.initials(of: "grace") == "G")
        #expect(MemberColor.initials(of: "  ") == "?")
        #expect(MemberColor.hex(for: "user_ada") == MemberColor.hex(for: "user_ada"))
        #expect(MemberColor.palette.contains(MemberColor.hex(for: "user_bob")))
        #expect(MemberColor.components(of: "#FF8000")?.red == 1)
        #expect(TeamRole.title("org:admin") == String(localized: "Admin"))
    }
}

nonisolated final class CallCount: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0

    var count: Int {
        lock.withLock { calls }
    }

    func add() {
        lock.withLock { calls += 1 }
    }
}
