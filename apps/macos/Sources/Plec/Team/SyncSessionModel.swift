import Foundation
import Observation
import PlecCore

nonisolated enum SyncDisplayStatus: Equatable, Sendable {
    case connecting
    case offline
    case syncing(UInt64)
    case synced
    case signedOut
    case error(String)

    enum Tone: Equatable, Sendable {
        case synced
        case syncing
        case quiet
        case failed
    }

    static let signInAgainMessage = "Sign in again"
    static let notSharedMessage = "This space is no longer shared with you"
    static let notFoundMessage = "This space was not found on the server"
    static let updateMessage = "Update Plec to keep syncing"

    init(_ state: SyncState) {
        switch state {
        case .offline: self = .offline
        case .connecting: self = .connecting
        case .syncing(let pending): self = .syncing(pending)
        case .synced: self = .synced
        case .error(let message): self = .error(message)
        }
    }

    var tone: Tone {
        switch self {
        case .synced: .synced
        case .syncing: .syncing
        case .connecting, .offline, .signedOut: .quiet
        case .error: .failed
        }
    }

    var needsSignIn: Bool {
        self == .signedOut || self == .error(Self.signInAgainMessage)
    }

    var shortTitle: String {
        switch self {
        case .synced: String(localized: "Synced")
        case .syncing: String(localized: "Syncing")
        case .connecting: String(localized: "Connecting")
        case .offline: String(localized: "Offline")
        case .signedOut: String(localized: "Not syncing")
        case .error: String(localized: "Sync stopped")
        }
    }

    var title: String {
        switch self {
        case .syncing(let pending): String(localized: "Syncing changes: \(Int(pending))")
        default: shortTitle
        }
    }

    var explanation: String {
        switch self {
        case .synced:
            String(localized: "Everything in this space matches what your team sees.")
        case .syncing:
            String(localized: "Your latest changes are on their way to the team. You can keep working.")
        case .connecting:
            String(localized: "Plec is connecting to the sync server.")
        case .offline:
            String(localized: "Plec cannot reach the sync server right now. Your changes are kept on this Mac and will sync when it is back online.")
        case .signedOut:
            String(localized: "This space is shared with a team. Sign in to keep it in sync.")
        case .error(let message):
            Self.explain(message) + " " + String(localized: "Your files stay on this Mac.")
        }
    }

    private static func explain(_ message: String) -> String {
        switch message {
        case signInAgainMessage: TeamStrings.signInAgain
        case notSharedMessage: String(localized: "This space is no longer shared with your account.")
        case notFoundMessage: String(localized: "This space was not found on the sync server.")
        case updateMessage: String(localized: "This version of Plec is too old to sync. Update Plec to keep syncing.")
        default: message
        }
    }
}

nonisolated struct GraphPulse: Equatable, Sendable {
    static let duration: TimeInterval = 2.4

    let ids: Set<String>
    let startedAt: Date

    func progress(at date: Date, reduceMotion: Bool) -> Double? {
        guard !reduceMotion else {
            return nil
        }
        let elapsed = date.timeIntervalSince(startedAt)
        guard elapsed >= 0, elapsed <= Self.duration else {
            return nil
        }
        return elapsed / Self.duration
    }
}

nonisolated struct PresenceAvatar: Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let colorHex: String
    let isOnline: Bool
}

nonisolated struct ObjectViewer: Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let colorHex: String
    let isEditing: Bool

    var activity: String {
        isEditing
            ? String(localized: "\(name) is editing")
            : String(localized: "\(name) is viewing")
    }

    static func summary(of viewers: [ObjectViewer]) -> String {
        viewers.map(\.activity).joined(separator: ", ")
    }

    static func grouped(_ records: [PresenceRecord], excluding userID: String?) -> [String: [ObjectViewer]] {
        var byObject: [String: [String: ObjectViewer]] = [:]
        for record in records where record.userId != userID {
            guard let objectID = record.objectId, !objectID.isEmpty else {
                continue
            }
            let viewer = ObjectViewer(
                id: record.userId,
                name: record.name,
                colorHex: record.color,
                isEditing: record.editing
            )
            if let known = byObject[objectID]?[record.userId], known.isEditing {
                continue
            }
            byObject[objectID, default: [:]][record.userId] = viewer
        }
        return byObject.mapValues { viewers in
            viewers.values.sorted { first, second in
                if first.isEditing != second.isEditing {
                    return first.isEditing
                }
                return first.name.localizedStandardCompare(second.name) == .orderedAscending
            }
        }
    }
}

nonisolated enum PresenceTarget {
    static let boardPrefix = "board:"

    static func board(_ path: String) -> String {
        boardPrefix + path
    }
}

nonisolated enum SessionEvent: Sendable {
    case status(SyncState)
    case presence([PresenceRecord])
    case remote([String])
    case problems([String])
}

nonisolated final class SessionEventRelay: SyncObserver {
    private let continuation: AsyncStream<SessionEvent>.Continuation

    init(_ continuation: AsyncStream<SessionEvent>.Continuation) {
        self.continuation = continuation
    }

    func statusChanged(status: SyncState) {
        continuation.yield(.status(status))
    }

    func presenceChanged(members: [PresenceRecord]) {
        continuation.yield(.presence(members))
    }

    func remoteObjectsChanged(objectIds: [String]) {
        continuation.yield(.remote(objectIds))
    }

    func problemsReported(problems: [String]) {
        continuation.yield(.problems(problems))
    }
}

nonisolated final class SessionStopper: @unchecked Sendable {
    private let group = DispatchGroup()

    func stop(_ session: any SyncSessionProtocol, after previous: Task<Void, Never>?) -> Task<Void, Never> {
        group.enter()
        let group = group
        return Task.detached(priority: .userInitiated) {
            await previous?.value
            session.stop()
            group.leave()
        }
    }

    func waitForPendingStops(timeout: TimeInterval) {
        _ = group.wait(timeout: .now() + timeout)
    }
}

typealias SyncSessionStarter = @Sendable (
    Workspace, String, PresenceRecord, any SyncTokens, any SyncObserver
) throws -> any SyncSessionProtocol

@Observable
final class SyncSessionModel {
    static let shownAvatars = 5
    static let keptProblems = 20

    private(set) var link: LinkRecord?
    private(set) var status: SyncDisplayStatus?
    private(set) var online: [PresenceRecord] = []
    private(set) var members: [MemberRecord] = []
    private(set) var problems: [String] = []
    private(set) var pulse: GraphPulse?
    private(set) var userID: String?
    private(set) var viewersByObject: [String: [ObjectViewer]] = [:]

    @ObservationIgnored var remoteObjectsChanged: (([String]) -> Void)?
    @ObservationIgnored private let account: AccountModel
    @ObservationIgnored private let teamSpaces: TeamSpacesModel
    @ObservationIgnored private let starter: SyncSessionStarter
    @ObservationIgnored private let linkReader: @Sendable (String) -> LinkRecord?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let editingWindow: Duration
    @ObservationIgnored private let stopper = SessionStopper()
    @ObservationIgnored private var session: (any SyncSessionProtocol)?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var listening: Task<Void, Never>?
    @ObservationIgnored private var loadingMembers: Task<Void, Never>?
    @ObservationIgnored private var stopping: Task<Void, Never>?
    @ObservationIgnored private var viewing: String?
    @ObservationIgnored private var isEditing = false
    @ObservationIgnored private var editingEnds: Task<Void, Never>?

    static let defaultEditingWindow = Duration.seconds(8)

    init(
        account: AccountModel,
        teamSpaces: TeamSpacesModel,
        starter: @escaping SyncSessionStarter = SyncSessionModel.liveStarter,
        linkReader: @escaping @Sendable (String) -> LinkRecord? = { syncLink(spacePath: $0) },
        now: @escaping () -> Date = Date.init,
        editingWindow: Duration = SyncSessionModel.defaultEditingWindow
    ) {
        self.account = account
        self.teamSpaces = teamSpaces
        self.starter = starter
        self.linkReader = linkReader
        self.now = now
        self.editingWindow = editingWindow
    }

    func viewers(of objectID: String) -> [ObjectViewer] {
        viewersByObject[objectID] ?? []
    }

    func viewers(ofBoard path: String) -> [ObjectViewer] {
        viewers(of: PresenceTarget.board(path))
    }

    nonisolated static let liveStarter: SyncSessionStarter = { workspace, clientID, user, tokens, observer in
        try SyncSession.start(
            workspace: workspace,
            clientId: clientID,
            user: user,
            tokens: tokens,
            observer: observer
        )
    }

    var avatars: [PresenceAvatar] {
        var seen: Set<String> = []
        var present: [PresenceAvatar] = []
        for record in online where record.userId != userID && seen.insert(record.userId).inserted {
            present.append(
                PresenceAvatar(id: record.userId, name: record.name, colorHex: record.color, isOnline: true)
            )
        }
        var away: [PresenceAvatar] = []
        for member in members where member.userId != userID && seen.insert(member.userId).inserted {
            away.append(
                PresenceAvatar(
                    id: member.userId,
                    name: member.name,
                    colorHex: MemberColor.hex(for: member.userId),
                    isOnline: false
                )
            )
        }
        return present.sorted(by: Self.byName) + away.sorted(by: Self.byName)
    }

    var visibleAvatars: [PresenceAvatar] {
        Array(avatars.prefix(Self.shownAvatars))
    }

    var overflowCount: Int {
        max(avatars.count - Self.shownAvatars, 0)
    }

    var onlineCount: Int {
        avatars.filter(\.isOnline).count
    }

    private static func byName(_ first: PresenceAvatar, _ second: PresenceAvatar) -> Bool {
        first.name.localizedStandardCompare(second.name) == .orderedAscending
    }

    func open(workspace: Workspace, path: String) async {
        close()
        let generation = generation
        let reader = linkReader
        let link = await Task.detached(priority: .utility) {
            reader(path)
        }.value
        await stopping?.value
        guard generation == self.generation else {
            return
        }
        self.link = link
        guard let link else {
            return
        }
        guard let user = account.user else {
            status = .signedOut
            return
        }
        userID = user.id
        status = .connecting
        let (events, continuation) = AsyncStream.makeStream(of: SessionEvent.self)
        let relay = SessionEventRelay(continuation)
        let presence = teamSpaces.presence(for: user)
        let clientID = teamSpaces.clientID
        let tokens = account.tokens
        let starter = starter
        let started: any SyncSessionProtocol
        do {
            started = try await Task.detached(priority: .userInitiated) {
                try starter(workspace, clientID, presence, tokens, relay)
            }.value
        } catch {
            continuation.finish()
            if generation == self.generation {
                status = .error(describeSync(error))
            }
            return
        }
        guard generation == self.generation else {
            continuation.finish()
            stopping = stopper.stop(started, after: stopping)
            return
        }
        session = started
        isEditing = false
        if let viewing {
            started.setViewing(objectId: viewing)
        }
        listening = Task { [weak self] in
            for await event in events {
                self?.apply(event, generation: generation)
            }
        }
        loadingMembers = Task { [weak self] in
            guard let found = await self?.teamSpaces.members(of: link.spaceId) else {
                return
            }
            guard let self, generation == self.generation else {
                return
            }
            members = found
        }
    }

    func close() {
        generation += 1
        listening?.cancel()
        listening = nil
        loadingMembers?.cancel()
        loadingMembers = nil
        link = nil
        status = nil
        online = []
        members = []
        problems = []
        pulse = nil
        userID = nil
        viewersByObject = [:]
        editingEnds?.cancel()
        editingEnds = nil
        isEditing = false
        guard let session else {
            return
        }
        self.session = nil
        stopping = stopper.stop(session, after: stopping)
    }

    func stopNow() {
        generation += 1
        listening?.cancel()
        let current = session
        session = nil
        current?.stop()
        stopper.waitForPendingStops(timeout: 3)
    }

    func setViewing(_ objectID: String?) {
        viewing = objectID
        editingEnds?.cancel()
        editingEnds = nil
        isEditing = false
        session?.setViewing(objectId: objectID)
    }

    func noteEditing() {
        guard let session, viewing != nil else {
            return
        }
        if !isEditing {
            isEditing = true
            session.setEditing(editing: true)
        }
        editingEnds?.cancel()
        let window = editingWindow
        editingEnds = Task { [weak self] in
            try? await Task.sleep(for: window)
            guard !Task.isCancelled else {
                return
            }
            self?.stopEditing()
        }
    }

    func stopEditing() {
        editingEnds?.cancel()
        editingEnds = nil
        guard isEditing else {
            return
        }
        isEditing = false
        session?.setEditing(editing: false)
    }

    private func apply(_ event: SessionEvent, generation: Int) {
        guard generation == self.generation else {
            return
        }
        switch event {
        case .status(let state):
            status = SyncDisplayStatus(state)
        case .presence(let records):
            online = records
            let grouped = ObjectViewer.grouped(records, excluding: userID)
            if grouped != viewersByObject {
                viewersByObject = grouped
            }
        case .remote(let ids):
            pulse = GraphPulse(ids: Set(ids), startedAt: now())
            remoteObjectsChanged?(ids)
        case .problems(let found):
            problems = Array((problems + found).suffix(Self.keptProblems))
        }
    }
}
