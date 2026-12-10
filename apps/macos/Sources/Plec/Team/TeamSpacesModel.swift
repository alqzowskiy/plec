import Foundation
import Observation
import PlecCore

nonisolated struct TransferProgress: Equatable, Sendable {
    var phase: SyncPhase
    var completed: UInt64
    var total: UInt64

    static let starting = TransferProgress(phase: .preparing, completed: 0, total: 0)

    var fraction: Double? {
        guard total > 0 else {
            return nil
        }
        return min(Double(completed) / Double(total), 1)
    }

    var label: String {
        let done = Int(min(completed, total))
        let all = Int(total)
        switch phase {
        case .preparing:
            return String(localized: "Preparing the space…")
        case .uploadingAttachments:
            return String(localized: "Uploading attachments: \(done) of \(all)")
        case .sendingDocuments:
            return total == 0
                ? String(localized: "Sending notes and boards…")
                : String(localized: "Sending notes and boards: \(done) of \(all)")
        case .receivingDocuments:
            return total == 0
                ? String(localized: "Receiving notes and boards…")
                : String(localized: "Receiving notes and boards: \(done) of \(all)")
        case .finishing:
            return String(localized: "Finishing…")
        }
    }
}

nonisolated final class ProgressRelay: SyncProgress, @unchecked Sendable {
    private let report: @Sendable (TransferProgress) -> Void
    private let lock = NSLock()
    private var cancelled = false

    init(_ report: @escaping @Sendable (TransferProgress) -> Void) {
        self.report = report
    }

    func progress(phase: SyncPhase, completed: UInt64, total: UInt64) {
        report(TransferProgress(phase: phase, completed: completed, total: total))
    }

    func cancel() {
        lock.withLock { cancelled = true }
    }

    func isCancelled() -> Bool {
        lock.withLock { cancelled }
    }
}

nonisolated enum DeviceIdentity {
    static let clientIDKey = "team.clientID"

    static func clientID(in defaults: UserDefaults = .standard) -> String {
        if let existing = defaults.string(forKey: clientIDKey), !existing.isEmpty {
            return existing
        }
        let created = UUID().uuidString.lowercased()
        defaults.set(created, forKey: clientIDKey)
        return created
    }
}

@Observable
final class TeamSpacesModel {
    enum Activity: Equatable {
        case idle
        case working(TransferProgress)
        case cancelling
        case failed(String)
        case finished
        case cancelled
    }

    private(set) var spaces: [SharedSpaceRecord] = []
    private(set) var localSpaceIDs: Set<String> = []
    private(set) var isLoading = false
    private(set) var listProblem: String?
    private(set) var sharing: Activity = .idle
    private(set) var joining: Activity = .idle

    @ObservationIgnored let account: AccountModel
    @ObservationIgnored private let makeClientID: () -> String
    @ObservationIgnored private let makeService: () -> any SyncSpacesProtocol
    @ObservationIgnored private var cachedService: (any SyncSpacesProtocol)?
    @ObservationIgnored private var cachedClientID: String?
    @ObservationIgnored private var sharingRelay: ProgressRelay?
    @ObservationIgnored private var joiningRelay: ProgressRelay?

    init(
        account: AccountModel,
        clientID: @autoclosure @escaping () -> String,
        service: @escaping () -> any SyncSpacesProtocol
    ) {
        self.account = account
        makeClientID = clientID
        makeService = service
    }

    static func live(account: AccountModel) -> TeamSpacesModel {
        let server = account.service.server()
        return TeamSpacesModel(account: account, clientID: DeviceIdentity.clientID()) {
            SyncSpaces(server: server, clientId: DeviceIdentity.clientID())
        }
    }

    var clientID: String {
        if let cachedClientID {
            return cachedClientID
        }
        let created = makeClientID()
        cachedClientID = created
        return created
    }

    var service: any SyncSpacesProtocol {
        if let cachedService {
            return cachedService
        }
        let created = makeService()
        cachedService = created
        return created
    }

    var available: [SharedSpaceRecord] {
        spaces.filter { !localSpaceIDs.contains($0.id) }
    }

    func presence(for user: UserRecord) -> PresenceRecord {
        PresenceRecord(
            clientId: clientID,
            userId: user.id,
            name: user.name,
            color: MemberColor.hex(for: user.id),
            objectId: nil,
            editing: false
        )
    }

    func refresh(localSpaceIDs: Set<String>) async {
        self.localSpaceIDs = localSpaceIDs
        guard account.isSignedIn else {
            clear()
            return
        }
        isLoading = true
        defer {
            isLoading = false
        }
        let service = service
        do {
            spaces = try await account.authorized { try service.list(accessToken: $0) }
            listProblem = nil
        } catch {
            listProblem = describeSync(error)
        }
    }

    func clear() {
        spaces = []
        listProblem = nil
        sharing = .idle
        joining = .idle
    }

    func members(of spaceID: String) async -> [MemberRecord]? {
        guard account.isSignedIn else {
            return nil
        }
        let service = service
        return try? await account.authorized { try service.members(accessToken: $0, spaceId: spaceID) }
    }

    func share(workspace: Workspace, team: TeamRecord, name: String) async -> SharedSpaceRecord? {
        guard let user = account.user else {
            sharing = .failed(TeamStrings.signInAgain)
            return nil
        }
        sharing = .working(.starting)
        let service = service
        let tokens = account.tokens
        let presence = presence(for: user)
        let relay = ProgressRelay { [weak self] progress in
            Task { @MainActor in
                self?.report(sharing: progress)
            }
        }
        sharingRelay = relay
        defer {
            sharingRelay = nil
        }
        do {
            let shared = try await Task.detached(priority: .userInitiated) {
                try service.share(
                    workspace: workspace,
                    orgId: team.id,
                    name: name,
                    user: presence,
                    tokens: tokens,
                    progress: relay
                )
            }.value
            sharing = .finished
            localSpaceIDs.insert(shared.id)
            if !spaces.contains(where: { $0.id == shared.id }) {
                spaces.append(shared)
            }
            return shared
        } catch {
            sharing = relay.isCancelled() ? .cancelled : .failed(describeSync(error))
            return nil
        }
    }

    func join(_ space: SharedSpaceRecord, into folder: String) async -> String? {
        guard let user = account.user else {
            joining = .failed(TeamStrings.signInAgain)
            return nil
        }
        joining = .working(.starting)
        let service = service
        let tokens = account.tokens
        let presence = presence(for: user)
        let relay = ProgressRelay { [weak self] progress in
            Task { @MainActor in
                self?.report(joining: progress)
            }
        }
        joiningRelay = relay
        defer {
            joiningRelay = nil
        }
        do {
            let joined = try await Task.detached(priority: .userInitiated) {
                try service.join(
                    spaceId: space.id,
                    folder: folder,
                    user: presence,
                    tokens: tokens,
                    progress: relay
                )
            }.value
            joining = .finished
            localSpaceIDs.insert(space.id)
            return joined
        } catch {
            joining = relay.isCancelled() ? .cancelled : .failed(describeSync(error))
            return nil
        }
    }

    func cancelSharing() {
        guard case .working = sharing, let sharingRelay else {
            return
        }
        sharingRelay.cancel()
        sharing = .cancelling
    }

    func cancelJoining() {
        guard case .working = joining, let joiningRelay else {
            return
        }
        joiningRelay.cancel()
        joining = .cancelling
    }

    func resetSharing() {
        sharing = .idle
    }

    func reportSharingStarted() {
        sharing = .working(.starting)
    }

    func reportSharingFailure(_ message: String) {
        sharing = .failed(message)
    }

    func resetJoining() {
        joining = .idle
    }

    private func report(sharing progress: TransferProgress) {
        if case .working = sharing {
            sharing = .working(progress)
        }
    }

    private func report(joining progress: TransferProgress) {
        if case .working = joining {
            joining = .working(progress)
        }
    }
}
