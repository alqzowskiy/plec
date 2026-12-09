import Foundation
import PlecCore

@testable import Plec

nonisolated final class MemoryTokenStore: TokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var account: StoredAccount?
    private var saves = 0

    init(_ account: StoredAccount? = nil) {
        self.account = account
    }

    var saved: StoredAccount? {
        lock.withLock { account }
    }

    var saveCount: Int {
        lock.withLock { saves }
    }

    func load() -> StoredAccount? {
        lock.withLock { account }
    }

    func save(_ account: StoredAccount) throws {
        lock.withLock {
            self.account = account
            saves += 1
        }
    }

    func delete() {
        lock.withLock { account = nil }
    }
}

nonisolated enum TeamFixtures {
    static let ada = UserRecord(id: "user_ada", name: "Ada Lovelace", email: "ada@example.com", imageUrl: nil)
    static let lab = TeamRecord(id: "org_lab", name: "Analytical Lab", role: "org:admin")
    static let reading = TeamRecord(id: "org_reading", name: "Reading Group", role: "org:member")

    static func storedAda(refreshToken: String = "refresh-1") -> StoredAccount {
        StoredAccount(refreshToken: refreshToken, user: ada, teams: [lab])
    }
}

nonisolated final class FakeSyncAccount: SyncAccountProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var validAccess: Set<String> = ["access-1"]
    private var generation = 1
    private var log: [String] = []
    private var teams: [TeamRecord] = [TeamFixtures.lab]
    private var refusesRefresh = false
    private var refreshDelay: TimeInterval = 0

    var calls: [String] {
        lock.withLock { log }
    }

    func calls(_ prefix: String) -> [String] {
        calls.filter { $0.hasPrefix(prefix) }
    }

    func setTeams(_ teams: [TeamRecord]) {
        lock.withLock { self.teams = teams }
    }

    func refuseRefresh() {
        lock.withLock { refusesRefresh = true }
    }

    func expire(_ token: String) {
        lock.withLock { _ = validAccess.remove(token) }
    }

    func delayRefresh(by seconds: TimeInterval) {
        lock.withLock { refreshDelay = seconds }
    }

    private func record(_ call: String) {
        lock.withLock { log.append(call) }
    }

    func exchange(code: String) throws -> TokensRecord {
        record("exchange:\(code)")
        guard code == "good-code" else {
            throw SyncFailure.Rejected(message: "invalid code")
        }
        return TokensRecord(accessToken: "access-1", refreshToken: "refresh-1", user: TeamFixtures.ada)
    }

    func me(accessToken: String) throws -> MeRecord {
        record("me:\(accessToken)")
        let (valid, teams) = lock.withLock { (validAccess.contains(accessToken), self.teams) }
        guard valid else {
            throw SyncFailure.Unauthorized(message: "unauthorized")
        }
        return MeRecord(user: TeamFixtures.ada, teams: teams)
    }

    func refresh(refreshToken: String) throws -> TokensRecord {
        record("refresh:\(refreshToken)")
        let delay = lock.withLock { refreshDelay }
        if delay > 0 {
            Thread.sleep(forTimeInterval: delay)
        }
        return try lock.withLock {
            guard !refusesRefresh, refreshToken == "refresh-\(generation)" else {
                throw SyncFailure.Unauthorized(message: "unauthorized")
            }
            generation += 1
            validAccess.insert("access-\(generation)")
            return TokensRecord(
                accessToken: "access-\(generation)",
                refreshToken: "refresh-\(generation)",
                user: TeamFixtures.ada
            )
        }
    }

    func server() -> String {
        "https://sync.example.test"
    }

    func signInUrl(state: String) -> String {
        "https://sync.example.test/app/signin?state=\(state)"
    }

    func signOut(accessToken: String) throws {
        record("signout:\(accessToken)")
    }

    func teamPageUrl() -> String {
        "https://sync.example.test/team"
    }
}

final class OpenedURLs {
    private(set) var urls: [URL] = []

    func open(_ url: URL) {
        urls.append(url)
    }
}
