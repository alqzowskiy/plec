import AppKit
import Foundation
import Observation
import PlecCore

nonisolated enum TeamStrings {
    static var signInAgain: String {
        String(localized: "Your sign-in has expired. Sign in again to keep syncing.")
    }

    static var unexpectedCallback: String {
        String(localized: "This sign-in link was not started by Plec. Try signing in again.")
    }

    static var offline: String {
        String(localized: "Plec cannot reach the sync server. Check your connection and try again.")
    }

    static var adminsOnly: String {
        String(localized: "Only a team admin can do that.")
    }

    static var noLongerThere: String {
        String(localized: "This is no longer there. Someone may have answered or removed it already.")
    }

    static var noAddresses: String {
        String(localized: "Enter at least one email address.")
    }

    static func notAnAddress(_ text: String) -> String {
        String(localized: "“\(text)” is not an email address.")
    }
}

nonisolated func describeSync(_ error: any Error) -> String {
    switch error {
    case SyncFailure.Unauthorized:
        return TeamStrings.signInAgain
    case SyncFailure.Network:
        return TeamStrings.offline
    case SyncFailure.Refused(let status, let message):
        switch status {
        case 403: return TeamStrings.adminsOnly
        case 404: return TeamStrings.noLongerThere
        default: return message
        }
    case SyncFailure.Rejected(let message),
        SyncFailure.Storage(let message),
        SyncFailure.InvalidArgument(let message):
        return message
    default:
        return describe(error)
    }
}

nonisolated final class TokenVault: SyncTokens, @unchecked Sendable {
    private let service: any SyncAccountProtocol
    private let store: any TokenStore
    private let lock = NSLock()
    private let flight = NSLock()
    private let storage = NSLock()
    private var account: StoredAccount?
    private var access: String?
    private var generation: UInt64 = 0
    private var revocationHandler: (@Sendable () -> Void)?

    init(service: any SyncAccountProtocol, store: any TokenStore) {
        self.service = service
        self.store = store
    }

    var storedAccount: StoredAccount? {
        lock.withLock { account }
    }

    var currentAccessToken: String? {
        lock.withLock { access }
    }

    func onRevoked(_ handler: @escaping @Sendable () -> Void) {
        lock.withLock { revocationHandler = handler }
    }

    func restore() -> StoredAccount? {
        let loaded = store.load()
        lock.withLock {
            account = loaded
            access = nil
        }
        return loaded
    }

    func adopt(_ tokens: TokensRecord, teams: [TeamRecord]) throws {
        try storage.withLock {
            let stored = lock.withLock {
                install(tokens, teams: teams)
            }
            try store.save(stored)
        }
    }

    func update(user: UserRecord, teams: [TeamRecord]) {
        storage.withLock {
            let updated: StoredAccount? = lock.withLock {
                guard var current = account else {
                    return nil
                }
                current.name = user.name
                current.email = user.email
                current.imageURL = user.imageUrl
                current.teams = teams.map(StoredTeam.init)
                account = current
                return current
            }
            if let updated {
                try? store.save(updated)
            }
        }
    }

    func clear() {
        storage.withLock {
            store.delete()
            lock.withLock {
                forget()
            }
        }
    }

    func accessToken() throws -> String {
        if let access = currentAccessToken {
            return access
        }
        return try refresh()
    }

    func refresh() throws -> String {
        let seen = lock.withLock { generation }
        flight.lock()
        defer {
            flight.unlock()
        }
        let (current, latest, refreshToken, teams) = lock.withLock {
            (generation, access, account?.refreshToken, account?.teamRecords ?? [])
        }
        if current != seen, let latest {
            return latest
        }
        guard let refreshToken else {
            throw SyncFailure.Unauthorized(message: TeamStrings.signInAgain)
        }
        let tokens: TokensRecord
        do {
            tokens = try service.refresh(refreshToken: refreshToken)
        } catch SyncFailure.Unauthorized {
            if forget(ifStillAt: current) {
                let handler = lock.withLock { revocationHandler }
                handler?()
            }
            throw SyncFailure.Unauthorized(message: TeamStrings.signInAgain)
        }
        guard adopt(tokens, teams: teams, ifStillAt: current) else {
            throw SyncFailure.Unauthorized(message: TeamStrings.signInAgain)
        }
        return tokens.accessToken
    }

    private func adopt(_ tokens: TokensRecord, teams: [TeamRecord], ifStillAt expected: UInt64) -> Bool {
        storage.withLock {
            let stored: StoredAccount? = lock.withLock {
                guard generation == expected else {
                    return nil
                }
                return install(tokens, teams: teams)
            }
            guard let stored else {
                return false
            }
            try? store.save(stored)
            return true
        }
    }

    private func forget(ifStillAt expected: UInt64) -> Bool {
        storage.withLock {
            guard lock.withLock({ generation == expected }) else {
                return false
            }
            store.delete()
            lock.withLock {
                forget()
            }
            return true
        }
    }

    private func install(_ tokens: TokensRecord, teams: [TeamRecord]) -> StoredAccount {
        let stored = StoredAccount(refreshToken: tokens.refreshToken, user: tokens.user, teams: teams)
        account = stored
        access = tokens.accessToken
        generation += 1
        return stored
    }

    private func forget() {
        account = nil
        access = nil
        generation += 1
    }

    func authorized<Value>(_ call: (String) throws -> Value) throws -> Value {
        do {
            return try call(try accessToken())
        } catch SyncFailure.Unauthorized {
            return try call(try refresh())
        }
    }
}

nonisolated struct SignInCallback: Equatable, Sendable {
    let code: String
    let state: String

    init?(url: URL) {
        guard url.scheme?.lowercased() == "plec", url.host()?.lowercased() == "auth",
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        else {
            return nil
        }
        let value = { (name: String) in items.first { $0.name == name }?.value ?? "" }
        code = value("code")
        state = value("state")
    }
}

@Observable
final class AccountModel {
    enum State: Equatable {
        case signedOut
        case waitingForBrowser(state: String)
        case signedIn(user: UserRecord, teams: [TeamRecord])
        case error(String)
    }

    private(set) var state: State = .signedOut
    private(set) var isWorking = false

    @ObservationIgnored let service: any SyncAccountProtocol
    @ObservationIgnored let tokens: TokenVault
    @ObservationIgnored private let opener: (URL) -> Void
    @ObservationIgnored private let makeState: () -> String
    @ObservationIgnored var signInChanged: ((Bool) -> Void)?

    init(
        service: any SyncAccountProtocol,
        store: any TokenStore,
        opener: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) },
        makeState: @escaping () -> String = AccountModel.randomState
    ) {
        self.service = service
        tokens = TokenVault(service: service, store: store)
        self.opener = opener
        self.makeState = makeState
        tokens.onRevoked { [weak self] in
            Task { @MainActor in
                self?.revoked()
            }
        }
    }

    static func live() -> AccountModel {
        AccountModel(service: SyncAccount(server: defaultSyncServer()), store: KeychainTokenStore())
    }

    nonisolated static func randomState() -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            return UUID().uuidString + UUID().uuidString
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    var user: UserRecord? {
        if case .signedIn(let user, _) = state {
            return user
        }
        return nil
    }

    var teams: [TeamRecord] {
        if case .signedIn(_, let teams) = state {
            return teams
        }
        return []
    }

    var isSignedIn: Bool {
        user != nil
    }

    func restore() async {
        let tokens = tokens
        let stored = await Task.detached(priority: .utility) {
            tokens.restore()
        }.value
        guard let stored else {
            setState(.signedOut)
            return
        }
        setState(.signedIn(user: stored.user, teams: stored.teamRecords))
        await refreshProfile()
    }

    func signIn() {
        let state = makeState()
        guard let url = URL(string: service.signInUrl(state: state)) else {
            return
        }
        setState(.waitingForBrowser(state: state))
        opener(url)
    }

    func cancelSignIn() {
        if case .waitingForBrowser = state {
            setState(.signedOut)
        }
    }

    @discardableResult
    func handle(url: URL) async -> Bool {
        guard let callback = SignInCallback(url: url) else {
            return false
        }
        guard case .waitingForBrowser(let expected) = state, callback.state == expected else {
            return true
        }
        guard !callback.code.isEmpty else {
            setState(.error(TeamStrings.unexpectedCallback))
            return true
        }
        isWorking = true
        defer {
            isWorking = false
        }
        let service = service
        do {
            let (signedIn, teams) = try await Task.detached(priority: .userInitiated) {
                let signedIn = try service.exchange(code: callback.code)
                let teams = (try? service.me(accessToken: signedIn.accessToken).teams) ?? []
                return (signedIn, teams)
            }.value
            guard case .waitingForBrowser(expected) = state else {
                await Task.detached(priority: .utility) {
                    try? service.signOut(accessToken: signedIn.accessToken)
                }.value
                return true
            }
            do {
                try tokens.adopt(signedIn, teams: teams)
            } catch {
                tokens.clear()
                throw error
            }
            setState(.signedIn(user: signedIn.user, teams: teams))
        } catch {
            if case .waitingForBrowser(expected) = state {
                setState(.error(describeSync(error)))
            }
        }
        return true
    }

    func refreshProfile() async {
        guard isSignedIn else {
            return
        }
        let service = service
        let tokens = tokens
        do {
            let me = try await authorized { try service.me(accessToken: $0) }
            tokens.update(user: me.user, teams: me.teams)
            if isSignedIn {
                setState(.signedIn(user: me.user, teams: me.teams))
            }
        } catch SyncFailure.Unauthorized {
            revoked()
        } catch {
            return
        }
    }

    func authorized<Value: Sendable>(
        _ call: @escaping @Sendable (String) throws -> Value
    ) async throws -> Value {
        let tokens = tokens
        return try await Task.detached(priority: .userInitiated) {
            try tokens.authorized(call)
        }.value
    }

    func signOut() async {
        let service = service
        let tokens = tokens
        let access = tokens.currentAccessToken
        tokens.clear()
        setState(.signedOut)
        guard let access else {
            return
        }
        await Task.detached(priority: .utility) {
            try? service.signOut(accessToken: access)
        }.value
    }

    private func revoked() {
        guard isSignedIn else {
            return
        }
        setState(.error(TeamStrings.signInAgain))
    }

    private func setState(_ next: State) {
        let wasSignedIn = isSignedIn
        state = next
        if wasSignedIn != isSignedIn {
            signInChanged?(isSignedIn)
        }
    }
}
