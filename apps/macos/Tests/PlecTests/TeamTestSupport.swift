import Foundation
import PlecCore
import Testing

@testable import Plec

nonisolated final class MemoryTokenStore: TokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var account: StoredAccount?
    private var saves = 0
    private var refusesSaves = false

    init(_ account: StoredAccount? = nil) {
        self.account = account
    }

    func refuseSaves() {
        lock.withLock { refusesSaves = true }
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
        try lock.withLock {
            if refusesSaves {
                throw TokenStoreError.keychain(-25308)
            }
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

    static func writeLink(into root: String, spaceID: String) throws {
        let folder = URL(fileURLWithPath: root).appending(path: ".plec/sync", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let link = ["server": "https://sync.example.test", "space_id": spaceID, "user_id": ada.id]
        try JSONSerialization.data(withJSONObject: link).write(to: folder.appending(path: "link.json"))
    }
}

func waitFor(_ what: String, _ condition: () -> Bool) async {
    for _ in 0..<500 {
        if condition() {
            return
        }
        try? await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("timed out waiting for \(what)")
}

func onOwnThread<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value) async throws -> Value {
    try await withCheckedThrowingContinuation { continuation in
        Thread {
            continuation.resume(with: Result { try work() })
        }.start()
    }
}

nonisolated final class CallGates: @unchecked Sendable {
    private let lock = NSLock()
    private var gates: [String: DispatchSemaphore] = [:]

    func hold(_ call: String) {
        lock.withLock { gates[call] = DispatchSemaphore(value: 0) }
    }

    func release(_ call: String) {
        lock.withLock { gates.removeValue(forKey: call) }?.signal()
    }

    func pass(_ call: String) {
        lock.withLock { gates[call] }?.wait()
    }
}

nonisolated final class FakeSyncAccount: SyncAccountProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var validAccess: Set<String> = ["access-1"]
    private var generation = 1
    private var log: [String] = []
    private var teams: [TeamRecord] = [TeamFixtures.lab]
    private var refusesRefresh = false
    private let gates = CallGates()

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

    func hold(_ call: String) {
        gates.hold(call)
    }

    func release(_ call: String) {
        gates.release(call)
    }

    private func record(_ call: String) {
        lock.withLock { log.append(call) }
    }

    func exchange(code: String) throws -> TokensRecord {
        record("exchange:\(code)")
        gates.pass("exchange")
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
        gates.pass("refresh")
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

    private var pending: [InvitationRecord] = []
    private var rosters: [String: [MemberRecord]] = [:]
    private var sent: [String: [TeamInvitationRecord]] = [:]
    private var teamFailure: SyncFailure?
    private var createdTeams = 0

    func setInvitations(_ invitations: [InvitationRecord]) {
        lock.withLock { pending = invitations }
    }

    func setRoster(_ members: [MemberRecord], of teamID: String) {
        lock.withLock { rosters[teamID] = members }
    }

    func setSent(_ invitations: [TeamInvitationRecord], of teamID: String) {
        lock.withLock { sent[teamID] = invitations }
    }

    func failTeamCalls(with failure: SyncFailure?) {
        lock.withLock { teamFailure = failure }
    }

    var currentTeams: [TeamRecord] {
        lock.withLock { teams }
    }

    private func teamCall(_ call: String, _ accessToken: String) throws {
        record(call)
        let (valid, failure) = lock.withLock { (validAccess.contains(accessToken), teamFailure) }
        guard valid else {
            throw SyncFailure.Unauthorized(message: "unauthorized")
        }
        if let failure {
            throw failure
        }
    }

    func createTeam(accessToken: String, name: String) throws -> TeamRecord {
        try teamCall("createTeam:\(name)", accessToken)
        return lock.withLock {
            createdTeams += 1
            let team = TeamRecord(id: "org_new_\(createdTeams)", name: name, role: "org:admin")
            teams.append(team)
            rosters[team.id] = [
                MemberRecord(
                    userId: TeamFixtures.ada.id,
                    name: TeamFixtures.ada.name,
                    email: TeamFixtures.ada.email,
                    imageUrl: nil,
                    role: "org:admin"
                )
            ]
            return team
        }
    }

    func invitations(accessToken: String) throws -> [InvitationRecord] {
        try teamCall("invitations", accessToken)
        return lock.withLock { pending }
    }

    func acceptInvitation(accessToken: String, invitationId: String) throws -> TeamRecord {
        try teamCall("accept:\(invitationId)", accessToken)
        return try lock.withLock {
            guard let index = pending.firstIndex(where: { $0.id == invitationId }) else {
                throw SyncFailure.Refused(status: 404, message: "Invitation not found")
            }
            let invitation = pending.remove(at: index)
            let team = TeamRecord(id: invitation.teamId, name: invitation.teamName, role: invitation.role)
            teams.append(team)
            return team
        }
    }

    func declineInvitation(accessToken: String, invitationId: String) throws {
        try teamCall("decline:\(invitationId)", accessToken)
        lock.withLock { pending.removeAll { $0.id == invitationId } }
    }

    func teamMembers(accessToken: String, teamId: String) throws -> [MemberRecord] {
        try teamCall("members:\(teamId)", accessToken)
        return lock.withLock { rosters[teamId] ?? [] }
    }

    func removeMember(accessToken: String, teamId: String, userId: String) throws {
        try teamCall("remove:\(teamId):\(userId)", accessToken)
        lock.withLock { rosters[teamId]?.removeAll { $0.userId == userId } }
    }

    func leaveTeam(accessToken: String, teamId: String) throws {
        try teamCall("leave:\(teamId)", accessToken)
        lock.withLock {
            teams.removeAll { $0.id == teamId }
            rosters[teamId] = nil
        }
    }

    func teamInvitations(accessToken: String, teamId: String) throws -> [TeamInvitationRecord] {
        try teamCall("sent:\(teamId)", accessToken)
        return lock.withLock { sent[teamId] ?? [] }
    }

    func invite(accessToken: String, teamId: String, emails: [String], role: String?) throws -> [TeamInvitationRecord] {
        try teamCall("invite:\(teamId):\(emails.joined(separator: ",")):\(role ?? "-")", accessToken)
        return lock.withLock {
            let created = emails.enumerated().map { index, email in
                TeamInvitationRecord(
                    id: "orginv_\((sent[teamId]?.count ?? 0) + index + 1)",
                    email: email,
                    role: role ?? "org:member",
                    createdAt: 1
                )
            }
            sent[teamId, default: []].append(contentsOf: created)
            return created
        }
    }

    func revokeInvitation(accessToken: String, teamId: String, invitationId: String) throws {
        try teamCall("revoke:\(teamId):\(invitationId)", accessToken)
        lock.withLock { sent[teamId]?.removeAll { $0.id == invitationId } }
    }
}

final class OpenedURLs {
    private(set) var urls: [URL] = []

    func open(_ url: URL) {
        urls.append(url)
    }
}

nonisolated extension TeamFixtures {
    static let thesis = SharedSpaceRecord(id: "space-thesis", name: "Thesis", team: lab, memberCount: 3)
    static let reader = SharedSpaceRecord(id: "space-reader", name: "Reader", team: reading, memberCount: 5)
}

nonisolated final class FakeSyncSpaces: SyncSpacesProtocol, @unchecked Sendable {
    struct ShareRequest {
        let orgID: String
        let name: String
        let user: PresenceRecord
    }

    private let lock = NSLock()
    private var listed: [SharedSpaceRecord] = []
    private var accepted: String?
    private var listFailure: SyncFailure?
    private var shareFailure: SyncFailure?
    private var joinFailure: SyncFailure?
    private var shared = TeamFixtures.thesis
    private var joinedFolder = "/tmp/joined"
    private var steps: [(SyncPhase, UInt64, UInt64)] = []
    private var log: [String] = []
    private var requests: [ShareRequest] = []
    private var teamMembers: [MemberRecord] = []
    private var linksWhenSharing = false
    private var waitsForCancel = false
    private let gates = CallGates()

    var calls: [String] {
        lock.withLock { log }
    }

    var lastShare: ShareRequest? {
        lock.withLock { requests.last }
    }

    func setListed(_ spaces: [SharedSpaceRecord]) {
        lock.withLock { listed = spaces }
    }

    func setMembers(_ members: [MemberRecord]) {
        lock.withLock { teamMembers = members }
    }

    func acceptOnly(_ token: String) {
        lock.withLock { accepted = token }
    }

    func failList(with failure: SyncFailure) {
        lock.withLock { listFailure = failure }
    }

    func failShare(with failure: SyncFailure) {
        lock.withLock { shareFailure = failure }
    }

    func failJoin(with failure: SyncFailure) {
        lock.withLock { joinFailure = failure }
    }

    func setShared(_ space: SharedSpaceRecord) {
        lock.withLock { shared = space }
    }

    func setJoinedFolder(_ folder: String) {
        lock.withLock { joinedFolder = folder }
    }

    func setShareSteps(_ steps: [(SyncPhase, UInt64, UInt64)]) {
        lock.withLock { self.steps = steps }
    }

    func linkWhenSharing() {
        lock.withLock { linksWhenSharing = true }
    }

    func holdShares() {
        gates.hold("share")
    }

    func waitForCancel() {
        lock.withLock { waitsForCancel = true }
    }

    private func waitForCancelIfAsked(_ progress: SyncProgress) throws {
        guard lock.withLock({ waitsForCancel }) else {
            return
        }
        let deadline = Date().addingTimeInterval(5)
        while !progress.isCancelled() {
            guard Date() < deadline else {
                throw SyncFailure.Network(message: "nobody cancelled")
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
        throw SyncFailure.Cancelled(message: "Cancelled")
    }

    func releaseShares() {
        gates.release("share")
    }

    private func check(_ token: String) throws {
        let accepted = lock.withLock { self.accepted }
        if let accepted, token != accepted {
            throw SyncFailure.Unauthorized(message: "unauthorized")
        }
    }

    func list(accessToken: String) throws -> [SharedSpaceRecord] {
        lock.withLock { log.append("list:\(accessToken)") }
        try check(accessToken)
        if let failure = lock.withLock({ listFailure }) {
            throw failure
        }
        return lock.withLock { listed }
    }

    func members(accessToken: String, spaceId: String) throws -> [MemberRecord] {
        lock.withLock { log.append("members:\(spaceId)") }
        try check(accessToken)
        return lock.withLock { teamMembers }
    }

    func share(
        workspace: Workspace,
        orgId: String,
        name: String,
        user: PresenceRecord,
        tokens: SyncTokens,
        progress: SyncProgress
    ) throws -> SharedSpaceRecord {
        lock.withLock {
            log.append("share:\(orgId):\(name)")
            requests.append(ShareRequest(orgID: orgId, name: name, user: user))
        }
        _ = try tokens.accessToken()
        for (phase, completed, total) in lock.withLock({ steps }) {
            progress.progress(phase: phase, completed: completed, total: total)
        }
        gates.pass("share")
        try waitForCancelIfAsked(progress)
        if lock.withLock({ linksWhenSharing }) {
            try TeamFixtures.writeLink(into: workspace.rootPath(), spaceID: lock.withLock { shared.id })
        }
        if let failure = lock.withLock({ shareFailure }) {
            throw failure
        }
        return lock.withLock { shared }
    }

    func join(
        spaceId: String,
        folder: String,
        user: PresenceRecord,
        tokens: SyncTokens,
        progress: SyncProgress
    ) throws -> String {
        lock.withLock { log.append("join:\(spaceId):\(folder)") }
        _ = try tokens.accessToken()
        progress.progress(phase: .receivingDocuments, completed: 1, total: 2)
        try waitForCancelIfAsked(progress)
        if let failure = lock.withLock({ joinFailure }) {
            throw failure
        }
        return lock.withLock { joinedFolder }
    }
}

nonisolated final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var received: [TransferProgress] = []

    var values: [TransferProgress] {
        lock.withLock { received }
    }

    func append(_ progress: TransferProgress) {
        lock.withLock { received.append(progress) }
    }
}

nonisolated final class FakeSyncSession: SyncSessionProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var viewed: [String?] = []
    private var edits: [Bool] = []
    private var stopped = false
    private let onStop: @Sendable () -> Void

    init(onStop: @escaping @Sendable () -> Void) {
        self.onStop = onStop
    }

    var viewing: [String?] {
        lock.withLock { viewed }
    }

    var editing: [Bool] {
        lock.withLock { edits }
    }

    func setViewing(objectId: String?) {
        lock.withLock { viewed.append(objectId) }
    }

    func setEditing(editing: Bool) {
        lock.withLock { edits.append(editing) }
    }

    func status() -> SyncState {
        .connecting
    }

    func stop() {
        let first = lock.withLock {
            guard !stopped else {
                return false
            }
            stopped = true
            return true
        }
        if first {
            onStop()
        }
    }
}

nonisolated final class FakeSessionStarter: @unchecked Sendable {
    struct Start {
        let clientID: String
        let user: PresenceRecord
    }

    private let lock = NSLock()
    private var events: [String] = []
    private var starts: [Start] = []
    private var observers: [any SyncObserver] = []
    private var sessions: [FakeSyncSession] = []
    private var failure: SyncFailure?
    private var stopDelay: TimeInterval = 0

    var log: [String] {
        lock.withLock { events }
    }

    var lastStart: Start? {
        lock.withLock { starts.last }
    }

    var lastObserver: (any SyncObserver)? {
        lock.withLock { observers.last }
    }

    var lastSession: FakeSyncSession? {
        lock.withLock { sessions.last }
    }

    func fail(with failure: SyncFailure) {
        lock.withLock { self.failure = failure }
    }

    func slowStop(by seconds: TimeInterval) {
        lock.withLock { stopDelay = seconds }
    }

    func start(
        workspace: Workspace,
        clientID: String,
        user: PresenceRecord,
        tokens: any SyncTokens,
        observer: any SyncObserver
    ) throws -> any SyncSessionProtocol {
        if let failure = lock.withLock({ failure }) {
            throw failure
        }
        let delay = lock.withLock { stopDelay }
        let session = FakeSyncSession { [weak self] in
            if delay > 0 {
                Thread.sleep(forTimeInterval: delay)
            }
            self?.lock.withLock { self?.events.append("stop") }
        }
        lock.withLock {
            events.append("start")
            starts.append(Start(clientID: clientID, user: user))
            observers.append(observer)
            sessions.append(session)
        }
        return session
    }
}
