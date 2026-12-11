import Foundation
import PlecCore

extension ActivityEntry {
    nonisolated static let syncSessionPrefix = "sync:"

    nonisolated var isByAgent: Bool {
        !session.hasPrefix(Self.syncSessionPrefix)
    }

    nonisolated var countsAsUnseen: Bool {
        isByAgent && !undone
    }

    nonisolated var pulsedObjectID: String? {
        guard !action.concernsBoard, AgentNotice.Effect(action) != .trashed else {
            return nil
        }
        return objectId
    }
}

extension ActivityAction {
    nonisolated var concernsBoard: Bool {
        switch self {
        case .boardCreated, .boardChanged, .boardRenamed, .boardTrashed: true
        case .created, .imported, .updated, .linked, .unlinked, .trashed, .restored: false
        }
    }
}

nonisolated struct JournalMark: Codable, Equatable, Sendable {
    let entryID: String?
    let time: Date

    init(entryID: String?, time: Date) {
        self.entryID = entryID
        self.time = time
    }

    init(newestOf entries: [ActivityEntry], at time: Date) {
        self.init(entryID: entries.first?.id, time: time)
    }

    func entries(after entries: [ActivityEntry]) -> ArraySlice<ActivityEntry> {
        guard let entryID else {
            return entries[...]
        }
        if let index = entries.firstIndex(where: { $0.id == entryID }) {
            return entries[..<index]
        }
        let cutoff = time.timeIntervalSinceReferenceDate.rounded(.down)
        return entries.prefix(while: { entry in
            guard let date = ActivityClock.date(from: entry.time) else {
                return false
            }
            return date.timeIntervalSinceReferenceDate > cutoff
        })
    }

    func unseenCount(in entries: [ActivityEntry]) -> Int {
        self.entries(after: entries).count(where: \.countsAsUnseen)
    }
}

final class ActivitySeenMarks {
    private let defaults: UserDefaults?
    private var volatile: [String: Data] = [:]

    init(defaults: UserDefaults?) {
        self.defaults = defaults
    }

    static func live() -> ActivitySeenMarks {
        ActivitySeenMarks(defaults: AppEnvironment.isRunningTests ? nil : .standard)
    }

    func mark(inSpace path: String) -> JournalMark? {
        let key = Self.key(path)
        let stored = defaults.map { $0.data(forKey: key) } ?? volatile[key]
        guard let stored else {
            return nil
        }
        return try? JSONDecoder().decode(JournalMark.self, from: stored)
    }

    func remember(_ mark: JournalMark, inSpace path: String) {
        guard let encoded = try? JSONEncoder().encode(mark) else {
            return
        }
        let key = Self.key(path)
        guard let defaults else {
            volatile[key] = encoded
            return
        }
        defaults.set(encoded, forKey: key)
    }

    private static func key(_ path: String) -> String {
        "agentActivity.seen.\(path)"
    }
}

nonisolated struct AgentPulseRing: Equatable, Sendable {
    let spread: CGFloat
    let opacity: Double
    let lineWidth: CGFloat
}

nonisolated struct AgentPulses: Equatable, Sendable {
    static let duration: TimeInterval = 4.2
    static let wave: TimeInterval = 1.4

    private(set) var startedAt: [String: Date] = [:]

    var isEmpty: Bool {
        startedAt.isEmpty
    }

    var endsAt: Date? {
        startedAt.values.max()?.addingTimeInterval(Self.duration)
    }

    mutating func start(_ ids: [String], at date: Date) {
        for id in ids {
            startedAt[id] = date
        }
    }

    mutating func removeExpired(at date: Date) {
        startedAt = startedAt.filter { date.timeIntervalSince($0.value) < Self.duration }
    }

    func ring(for id: String, at date: Date, reduceMotion: Bool) -> AgentPulseRing? {
        guard let start = startedAt[id] else {
            return nil
        }
        let elapsed = date.timeIntervalSince(start)
        guard elapsed >= 0, elapsed < Self.duration else {
            return nil
        }
        if reduceMotion {
            return AgentPulseRing(spread: 3.5, opacity: 0.9 * (1 - elapsed / Self.duration), lineWidth: 1.5)
        }
        let remaining = 1 - elapsed.truncatingRemainder(dividingBy: Self.wave) / Self.wave
        return AgentPulseRing(
            spread: 2.5 + 11 * (1 - remaining * remaining),
            opacity: 0.7 * pow(remaining, 1.6),
            lineWidth: 1.5
        )
    }
}

nonisolated struct AgentNotice: Equatable, Identifiable, Sendable {
    nonisolated enum Effect: Equatable, Sendable {
        case created
        case changed
        case trashed
        case restored

        init(_ action: ActivityAction) {
            switch action {
            case .created, .imported, .boardCreated: self = .created
            case .updated, .linked, .unlinked, .boardChanged, .boardRenamed: self = .changed
            case .trashed, .boardTrashed: self = .trashed
            case .restored: self = .restored
            }
        }

        func followed(by next: Effect) -> Effect {
            if next == .trashed || self == .trashed {
                return next
            }
            return self
        }
    }

    nonisolated struct Subject: Equatable, Sendable {
        let key: String
        var title: String
        let isBoard: Bool
        var effect: Effect
    }

    static let mergeWindow: TimeInterval = 2
    static let titleLimit = 40
    static let actorLimit = 28
    static let unnamedActor = "Agent"

    let id: UUID
    let actor: String
    private(set) var subjects: [Subject] = []
    private(set) var lastArrival: Date

    init(id: UUID = UUID(), actor: String, at date: Date) {
        self.id = id
        self.actor = actor
        lastArrival = date
    }

    static func receiving(
        _ arrivals: [ActivityEntry],
        into current: AgentNotice?,
        at date: Date
    ) -> AgentNotice? {
        var notice = current
        for entry in arrivals.reversed() {
            let actor = entry.actor.trimmingCharacters(in: .whitespacesAndNewlines)
            var next = notice.flatMap { $0.accepts(actor, at: date) ? $0 : nil }
                ?? AgentNotice(actor: actor, at: date)
            next.add(entry, at: date)
            notice = next
        }
        return notice
    }

    func accepts(_ actor: String, at date: Date) -> Bool {
        actor == self.actor && date.timeIntervalSince(lastArrival) <= Self.mergeWindow
    }

    private mutating func add(_ entry: ActivityEntry, at date: Date) {
        lastArrival = date
        let key = entry.objectId ?? entry.path
        let effect = Effect(entry.action)
        if let index = subjects.firstIndex(where: { $0.key == key }) {
            subjects[index].effect = subjects[index].effect.followed(by: effect)
            subjects[index].title = entry.subject
        } else {
            subjects.append(
                Subject(key: key, title: entry.subject, isBoard: entry.action.concernsBoard, effect: effect)
            )
        }
    }

    var displayName: String {
        actor.isEmpty || actor == Self.unnamedActor
            ? String(localized: "An agent") : Self.shortened(actor, to: Self.actorLimit)
    }

    var message: String {
        let name = displayName
        if subjects.count == 1, let only = subjects.first {
            let title = Self.shortened(only.title, to: Self.titleLimit)
            switch only.effect {
            case .created: return String(localized: "\(name) created “\(title)”")
            case .changed: return String(localized: "\(name) changed “\(title)”")
            case .trashed: return String(localized: "\(name) moved “\(title)” to Trash")
            case .restored: return String(localized: "\(name) restored “\(title)”")
            }
        }
        let count = subjects.count
        if subjects.contains(where: \.isBoard) {
            return String(localized: "\(name) made \(count) changes")
        }
        if subjects.allSatisfy({ $0.effect == .created }) {
            return String(localized: "\(name) created \(count) notes")
        }
        if subjects.allSatisfy({ $0.effect == .trashed }) {
            return String(localized: "\(name) moved \(count) notes to Trash")
        }
        return String(localized: "\(name) changed \(count) notes")
    }

    private static func shortened(_ text: String, to limit: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else {
            return trimmed
        }
        return trimmed.prefix(limit - 1).trimmingCharacters(in: .whitespaces) + "…"
    }
}
