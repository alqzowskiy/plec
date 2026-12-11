import Foundation
import Observation
import PlecCore

@Observable
final class AgentActivityModel {
    typealias Journal = @Sendable () async throws -> [ActivityEntry]

    nonisolated struct Timing: Sendable {
        var noticeVisible: Duration
        var noticeLinger: Duration

        static let standard = Timing(noticeVisible: .seconds(5), noticeLinger: .seconds(2))
    }

    static let entryLimit: UInt32 = 300

    private(set) var unseenCount = 0
    private(set) var notice: AgentNotice?
    private(set) var pulses = AgentPulses()
    private(set) var journalVersion = 0

    @ObservationIgnored var isActivityOpen = false {
        didSet {
            guard isActivityOpen, !oldValue else {
                return
            }
            markSeen()
            dismissNotice()
        }
    }

    @ObservationIgnored private let seenMarks: ActivitySeenMarks
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let timing: Timing
    @ObservationIgnored private var space: String?
    @ObservationIgnored private var journal: Journal?
    @ObservationIgnored private var entries: [ActivityEntry] = []
    @ObservationIgnored private var known: JournalMark?
    @ObservationIgnored private var seen: JournalMark?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var noticeTimer: Task<Void, Never>?
    @ObservationIgnored private var pulseTimer: Task<Void, Never>?
    @ObservationIgnored private var isNoticeHovered = false

    init(
        seenMarks: ActivitySeenMarks = .live(),
        now: @escaping () -> Date = Date.init,
        timing: Timing = .standard
    ) {
        self.seenMarks = seenMarks
        self.now = now
        self.timing = timing
    }

    static func journal(of client: VaultClient) -> Journal {
        let limit = entryLimit
        return { try await client.perform { try $0.listActivity(limit: limit) } }
    }

    func open(space: String, journal: @escaping Journal) async {
        close()
        self.space = space
        self.journal = journal
        seen = seenMarks.mark(inSpace: space)
        await refresh()
    }

    func close() {
        generation += 1
        reading = nil
        noticeTimer?.cancel()
        noticeTimer = nil
        pulseTimer?.cancel()
        pulseTimer = nil
        space = nil
        journal = nil
        entries = []
        known = nil
        seen = nil
        isActivityOpen = false
        isNoticeHovered = false
        unseenCount = 0
        notice = nil
        pulses = AgentPulses()
    }

    func refresh() async {
        let previous = reading
        let generation = generation
        let current = Task { [weak self] in
            await previous?.value
            await self?.read(generation: generation)
        }
        reading = current
        await current.value
    }

    func markSeen() {
        guard let space, let known else {
            return
        }
        remember(JournalMark(entryID: known.entryID, time: now()), inSpace: space)
        unseenCount = 0
    }

    func dismissNotice() {
        noticeTimer?.cancel()
        noticeTimer = nil
        isNoticeHovered = false
        notice = nil
    }

    func setNoticeHovered(_ isHovered: Bool) {
        guard isHovered != isNoticeHovered, notice != nil else {
            return
        }
        isNoticeHovered = isHovered
        if isHovered {
            noticeTimer?.cancel()
            noticeTimer = nil
        } else {
            scheduleNoticeDismissal(after: timing.noticeLinger)
        }
    }

    private func read(generation: Int) async {
        guard generation == self.generation, let journal else {
            return
        }
        guard let fetched = try? await journal(), generation == self.generation, let space else {
            return
        }
        let date = now()
        let newest = JournalMark(newestOf: fetched, at: date)
        let arrivals = known.map { Array($0.entries(after: fetched).filter(\.countsAsUnseen)) } ?? []
        known = newest
        if seen == nil || isActivityOpen {
            remember(newest, inSpace: space)
        }
        unseenCount = seen?.unseenCount(in: fetched) ?? 0
        if fetched != entries {
            entries = fetched
            journalVersion += 1
        }
        if !arrivals.isEmpty {
            announce(arrivals, at: date)
        }
    }

    private func remember(_ mark: JournalMark, inSpace space: String) {
        seen = mark
        seenMarks.remember(mark, inSpace: space)
    }

    private func announce(_ arrivals: [ActivityEntry], at date: Date) {
        let pulsed = arrivals.compactMap(\.pulsedObjectID)
        if !pulsed.isEmpty {
            pulses.removeExpired(at: date)
            pulses.start(pulsed, at: date)
            schedulePulseCleanup()
        }
        guard !isActivityOpen else {
            return
        }
        let previous = notice?.id
        notice = AgentNotice.receiving(arrivals, into: notice, at: date)
        if notice?.id != previous {
            isNoticeHovered = false
        }
        scheduleNoticeDismissal(after: timing.noticeVisible)
    }

    private func scheduleNoticeDismissal(after delay: Duration) {
        noticeTimer?.cancel()
        noticeTimer = nil
        guard let shown = notice, !isNoticeHovered else {
            return
        }
        noticeTimer = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.notice == shown else {
                return
            }
            self.notice = nil
        }
    }

    private func schedulePulseCleanup() {
        pulseTimer?.cancel()
        guard let endsAt = pulses.endsAt else {
            pulseTimer = nil
            return
        }
        let delay = max(endsAt.timeIntervalSince(now()), 0)
        pulseTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else {
                return
            }
            self.pulses.removeExpired(at: endsAt)
        }
    }
}
