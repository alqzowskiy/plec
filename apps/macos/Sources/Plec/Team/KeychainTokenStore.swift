import Foundation
import PlecCore
import Security

nonisolated struct StoredTeam: Codable, Equatable, Sendable {
    var id: String
    var name: String
    var role: String

    init(_ team: TeamRecord) {
        id = team.id
        name = team.name
        role = team.role
    }

    var record: TeamRecord {
        TeamRecord(id: id, name: name, role: role)
    }
}

nonisolated struct StoredAccount: Codable, Equatable, Sendable {
    var refreshToken: String
    var userID: String
    var name: String
    var email: String
    var imageURL: String?
    var teams: [StoredTeam]

    init(refreshToken: String, user: UserRecord, teams: [TeamRecord]) {
        self.refreshToken = refreshToken
        userID = user.id
        name = user.name
        email = user.email
        imageURL = user.imageUrl
        self.teams = teams.map(StoredTeam.init)
    }

    var user: UserRecord {
        UserRecord(id: userID, name: name, email: email, imageUrl: imageURL)
    }

    var teamRecords: [TeamRecord] {
        teams.map(\.record)
    }
}

nonisolated protocol TokenStore: Sendable {
    func load() -> StoredAccount?
    func save(_ account: StoredAccount) throws
    func delete()
}

nonisolated enum TokenStoreError: Error, Equatable {
    case keychain(OSStatus)
}

nonisolated final class KeychainTokenStore: TokenStore {
    static let service = "io.github.alqzowskiy.plura.sync"

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
        ]
    }

    func load() -> StoredAccount? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
            let data = result as? Data
        else {
            return nil
        }
        return try? JSONDecoder().decode(StoredAccount.self, from: data)
    }

    func save(_ account: StoredAccount) throws {
        let data = try JSONEncoder().encode(account)
        delete()
        var item = baseQuery
        item[kSecAttrAccount as String] = account.userID
        item[kSecAttrLabel as String] = "Plec team sync"
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw TokenStoreError.keychain(status)
        }
    }

    func delete() {
        SecItemDelete(baseQuery as CFDictionary)
    }
}
