import Foundation
import PlecCore
import Testing

@testable import Plec

nonisolated final class FakeJournal: @unchecked Sendable {
    private let lock = NSLock()
    private var newestFirst: [ActivityEntry] = []

    func append(_ entries: ActivityEntry...) {
        lock.withLock { newestFirst.insert(contentsOf: entries.reversed(), at: 0) }
    }

    var read: AgentActivityModel.Journal {
        { [self] in lock.withLock { newestFirst } }
    }
}

final class TestClock {
    var date = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func advance(_ seconds: TimeInterval) {
        date = date.addingTimeInterval(seconds)
    }
}

func journalEntry(
    _ id: String,
    action: ActivityAction = .created,
    actor: String = "Claude Code",
    session: String = "session-1",
    subject: String? = nil,
    objectID: String? = nil,
    time: String = "2026-12-11T10:00:00Z",
    undone: Bool = false
) -> ActivityEntry {
    let isBoard = action.concernsBoard
    return ActivityEntry(
        id: id,
        time: time,
        actor: actor,
        session: session,
        action: action,
        subject: subject ?? "Note \(id)",
        objectType: nil,
        objectId: isBoard ? nil : objectID ?? "object-\(id)",
        path: isBoard ? "Boards/\(id).canvas" : "Ideas/\(id).md",
        fileCount: 1,
        undone: undone
    )
}

@MainActor
@Suite(.serialized)
struct AgentActivityTests {
    private static let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func model(
        clock: TestClock,
        marks: ActivitySeenMarks = ActivitySeenMarks(defaults: nil)
    ) -> AgentActivityModel {
        AgentActivityModel(seenMarks: marks, now: { clock.date })
    }

    private func eventually(within seconds: Int, _ what: String, _ condition: () -> Bool) async {
        for _ in 0..<(seconds * 100) {
            if condition() {
                return
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("timed out waiting for \(what)")
    }

    @Test
    func onlyAgentChangesAfterTheMarkAreUnseen() throws {
        let entries = [
            journalEntry("e5"),
            journalEntry("e4", actor: "Bob Babbage", session: "sync:user_bob"),
            journalEntry("e3", undone: true),
            journalEntry("e2"),
            journalEntry("e1"),
        ]
        #expect(JournalMark(entryID: "e2", time: Self.start).unseenCount(in: entries) == 1)
        #expect(JournalMark(entryID: "e5", time: Self.start).unseenCount(in: entries) == 0)
        #expect(JournalMark(entryID: nil, time: Self.start).unseenCount(in: entries) == 3)
        #expect(JournalMark(newestOf: entries, at: Self.start).entryID == "e5")
        #expect(JournalMark(newestOf: [], at: Self.start).entryID == nil)

        let markedAt = try #require(ActivityClock.date(from: "2026-12-11T10:00:00Z"))
        let pruned = [
            journalEntry("later", time: "2026-12-11T10:00:05Z"),
            journalEntry("same-second", time: "2026-12-11T10:00:00Z"),
            journalEntry("earlier", time: "2026-12-11T09:59:00Z"),
        ]
        let gone = JournalMark(entryID: "pruned", time: markedAt.addingTimeInterval(0.4))
        #expect(gone.entries(after: pruned).map(\.id) == ["later"])

        #expect(journalEntry("a", actor: "Plec", session: "sync:local").isByAgent == false)
        #expect(journalEntry("b", actor: "Team", session: "sync:team").isByAgent == false)
        #expect(journalEntry("c", actor: "Agent", session: "8d1f4c2e-0b7e-4a59-9f3e-2c64f1d0a7b1").isByAgent)
    }

    @Test
    func noticesMergeWithinTwoSecondsAndNameTheAgent() {
        let first = AgentNotice.receiving([journalEntry("a", subject: "Entropy")], into: nil, at: Self.start)
        #expect(first?.message == "Claude Code created “Entropy”")

        let merged = AgentNotice.receiving(
            [journalEntry("b", action: .updated, subject: "Surprise")],
            into: first,
            at: Self.start.addingTimeInterval(1.5)
        )
        #expect(merged?.id == first?.id)
        #expect(merged?.message == "Claude Code changed 2 notes")

        let sameNote = AgentNotice.receiving(
            [journalEntry("b-again", action: .updated, subject: "Surprise", objectID: "object-b")],
            into: merged,
            at: Self.start.addingTimeInterval(3)
        )
        #expect(sameNote?.id == first?.id)
        #expect(sameNote?.message == "Claude Code changed 2 notes")

        let afterAPause = AgentNotice.receiving(
            [journalEntry("c", action: .updated, subject: "Noise")],
            into: sameNote,
            at: Self.start.addingTimeInterval(5.5)
        )
        #expect(afterAPause?.id != first?.id)
        #expect(afterAPause?.message == "Claude Code changed “Noise”")

        let anotherAgent = AgentNotice.receiving(
            [journalEntry("d", actor: "Codex", subject: "Signal")],
            into: afterAPause,
            at: Self.start.addingTimeInterval(6)
        )
        #expect(anotherAgent?.id != afterAPause?.id)
        #expect(anotherAgent?.message == "Codex created “Signal”")
    }

    @Test
    func noticesDescribeWhatHappened() {
        func message(_ entries: [ActivityEntry]) -> String? {
            AgentNotice.receiving(entries, into: nil, at: Self.start)?.message
        }
        #expect(message([journalEntry("a", actor: "Agent", subject: "Entropy")]) == "An agent created “Entropy”")
        #expect(message([journalEntry("a", actor: "  ", subject: "Entropy")]) == "An agent created “Entropy”")
        #expect(message([journalEntry("g"), journalEntry("f")]) == "Claude Code created 2 notes")
        #expect(
            message([journalEntry("g", action: .trashed), journalEntry("f", action: .trashed)])
                == "Claude Code moved 2 notes to Trash"
        )
        #expect(
            message([journalEntry("g", action: .boardChanged), journalEntry("f", action: .updated)])
                == "Claude Code made 2 changes"
        )
        #expect(
            message([journalEntry("pipeline", action: .boardChanged, subject: "Pipeline")])
                == "Claude Code changed “Pipeline”"
        )
        #expect(message([journalEntry("r", action: .restored, subject: "Old idea")]) == "Claude Code restored “Old idea”")
        #expect(
            message([
                journalEntry("x2", action: .updated, subject: "Draft", objectID: "x"),
                journalEntry("x1", action: .created, subject: "Draft", objectID: "x"),
            ]) == "Claude Code created “Draft”"
        )
        #expect(
            message([
                journalEntry("y2", action: .trashed, subject: "Draft", objectID: "y"),
                journalEntry("y1", action: .created, subject: "Draft", objectID: "y"),
            ]) == "Claude Code moved “Draft” to Trash"
        )
        let long = String(repeating: "Semantic diversity ", count: 5)
        let shortened = message([journalEntry("l", subject: long)])
        #expect(shortened?.hasSuffix("…”") == true)
        #expect((shortened?.count ?? 0) < long.count)
    }

    @Test
    func pulsesRippleAndHoldStillWithReduceMotion() throws {
        var pulses = AgentPulses()
        #expect(pulses.isEmpty)
        #expect(pulses.endsAt == nil)
        pulses.start(["a"], at: Self.start)

        let first = try #require(pulses.ring(for: "a", at: Self.start, reduceMotion: false))
        let wider = try #require(
            pulses.ring(for: "a", at: Self.start.addingTimeInterval(AgentPulses.wave * 0.6), reduceMotion: false)
        )
        #expect(wider.spread > first.spread)
        #expect(wider.opacity < first.opacity)
        let nextWave = try #require(
            pulses.ring(for: "a", at: Self.start.addingTimeInterval(AgentPulses.wave + 0.01), reduceMotion: false)
        )
        #expect(nextWave.spread < wider.spread)
        #expect(pulses.ring(for: "a", at: Self.start.addingTimeInterval(AgentPulses.duration), reduceMotion: false) == nil)
        #expect(pulses.ring(for: "a", at: Self.start.addingTimeInterval(-0.1), reduceMotion: false) == nil)
        #expect(pulses.ring(for: "b", at: Self.start, reduceMotion: false) == nil)

        let still = try #require(pulses.ring(for: "a", at: Self.start.addingTimeInterval(0.5), reduceMotion: true))
        let fading = try #require(pulses.ring(for: "a", at: Self.start.addingTimeInterval(3), reduceMotion: true))
        #expect(still.spread == fading.spread)
        #expect(fading.opacity < still.opacity)

        pulses.start(["b"], at: Self.start.addingTimeInterval(2))
        #expect(pulses.endsAt == Self.start.addingTimeInterval(2 + AgentPulses.duration))
        pulses.removeExpired(at: Self.start.addingTimeInterval(AgentPulses.duration))
        #expect(Array(pulses.startedAt.keys) == ["b"])

        #expect(journalEntry("t", action: .trashed).pulsedObjectID == nil)
        #expect(journalEntry("p", action: .boardChanged).pulsedObjectID == nil)
        #expect(journalEntry("u", action: .linked).pulsedObjectID == "object-u")
    }

    @Test
    func startingIsQuietAndLaterAgentChangesAreCountedAndAnnounced() async {
        let journal = FakeJournal()
        journal.append(journalEntry("old"))
        let clock = TestClock()
        let activity = model(clock: clock)
        await activity.open(space: "/spaces/a", journal: journal.read)
        #expect(activity.unseenCount == 0)
        #expect(activity.notice == nil)
        #expect(activity.pulses.isEmpty)

        journal.append(journalEntry("bob", actor: "Bob Babbage", session: "sync:user_bob"))
        await activity.refresh()
        #expect(activity.unseenCount == 0)
        #expect(activity.notice == nil)
        #expect(activity.pulses.isEmpty)

        journal.append(journalEntry("new", subject: "Entropy"))
        await activity.refresh()
        #expect(activity.unseenCount == 1)
        #expect(activity.notice?.message == "Claude Code created “Entropy”")
        #expect(Array(activity.pulses.startedAt.keys) == ["object-new"])

        clock.advance(1)
        journal.append(journalEntry("next", action: .updated, subject: "Surprise"))
        await activity.refresh()
        #expect(activity.unseenCount == 2)
        #expect(activity.notice?.message == "Claude Code changed 2 notes")
        #expect(activity.pulses.startedAt.count == 2)

        let version = activity.journalVersion
        await activity.refresh()
        #expect(activity.journalVersion == version)
        #expect(activity.unseenCount == 2)

        activity.dismissNotice()
        #expect(activity.notice == nil)
        activity.close()
        #expect(activity.unseenCount == 0)
        #expect(activity.pulses.isEmpty)
    }

    @Test
    func openingAgentActivityClearsTheCountAndARestartKeepsItCleared() async {
        let journal = FakeJournal()
        let marks = ActivitySeenMarks(defaults: nil)
        let clock = TestClock()
        let first = model(clock: clock, marks: marks)
        await first.open(space: "/spaces/a", journal: journal.read)
        journal.append(journalEntry("one"), journalEntry("two"))
        await first.refresh()
        #expect(first.unseenCount == 2)
        #expect(first.notice?.message == "Claude Code created 2 notes")

        first.isActivityOpen = true
        #expect(first.unseenCount == 0)
        #expect(first.notice == nil)

        journal.append(journalEntry("three"))
        await first.refresh()
        #expect(first.unseenCount == 0)
        #expect(first.notice == nil)
        #expect(first.pulses.startedAt["object-three"] != nil)
        first.isActivityOpen = false
        first.close()

        let restarted = model(clock: clock, marks: marks)
        await restarted.open(space: "/spaces/a", journal: journal.read)
        #expect(restarted.unseenCount == 0)
        restarted.close()

        journal.append(journalEntry("while-closed"))
        let again = model(clock: clock, marks: marks)
        await again.open(space: "/spaces/a", journal: journal.read)
        #expect(again.unseenCount == 1)
        #expect(again.notice == nil)
        again.close()

        let otherSpace = model(clock: clock, marks: marks)
        await otherSpace.open(space: "/spaces/b", journal: journal.read)
        #expect(otherSpace.unseenCount == 0)
        otherSpace.close()
        #expect(marks.mark(inSpace: "/spaces/a")?.entryID == "three")
    }

    @Test
    func switchingSpacesDoesNotCountTheNextSpaceAsSeen() async {
        let first = FakeJournal()
        let second = FakeJournal()
        let marks = ActivitySeenMarks(defaults: nil)
        let clock = TestClock()
        let activity = model(clock: clock, marks: marks)
        await activity.open(space: "/spaces/a", journal: first.read)
        activity.isActivityOpen = true

        await activity.open(space: "/spaces/b", journal: second.read)
        #expect(!activity.isActivityOpen)
        second.append(journalEntry("arrived"))
        await activity.refresh()
        #expect(activity.unseenCount == 1)
        #expect(activity.notice != nil)

        activity.isActivityOpen = true
        #expect(activity.unseenCount == 0)
        #expect(marks.mark(inSpace: "/spaces/b")?.entryID == "arrived")
    }

    @Test
    func theLastSeenPointIsStoredPerSpaceInUserDefaults() throws {
        let suite = "plec.tests.agent-activity.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
        }
        let mark = JournalMark(entryID: "e7", time: Self.start)
        ActivitySeenMarks(defaults: defaults).remember(mark, inSpace: "/spaces/a")
        let reopened: UserDefaults = try #require(UserDefaults(suiteName: suite))
        let reloaded = ActivitySeenMarks(defaults: reopened)
        #expect(reloaded.mark(inSpace: "/spaces/a") == mark)
        #expect(reloaded.mark(inSpace: "/spaces/b") == nil)
    }

    @Test
    func theToastFadesOnItsOwnButStaysWhileThePointerIsOnIt() async {
        let journal = FakeJournal()
        let activity = AgentActivityModel(
            seenMarks: ActivitySeenMarks(defaults: nil),
            timing: AgentActivityModel.Timing(noticeVisible: .milliseconds(80), noticeLinger: .milliseconds(80))
        )
        await activity.open(space: "/spaces/a", journal: journal.read)
        journal.append(journalEntry("one"))
        await activity.refresh()
        #expect(activity.notice != nil)
        await eventually(within: 5, "the toast to fade") { activity.notice == nil }

        journal.append(journalEntry("two"))
        await activity.refresh()
        activity.setNoticeHovered(true)
        try? await Task.sleep(for: .milliseconds(300))
        #expect(activity.notice != nil)
        activity.setNoticeHovered(false)
        await eventually(within: 5, "the toast to fade after the pointer leaves") { activity.notice == nil }
        #expect(activity.unseenCount == 2)
    }

    @Test
    func agentChangesToASpaceReachTheAppModel() async throws {
        let vault = try await SampleVault.make()
        defer {
            vault.remove()
        }
        let activity = vault.model.agentActivity
        #expect(activity.unseenCount == 0)
        #expect(activity.notice == nil)

        let agent = try Workspace.open(
            path: vault.root.path(percentEncoded: false),
            language: .english,
            seedsStarterData: false
        )
        agent.setActor(name: "Claude Code", session: "session-under-test")
        let draft = { (title: String) in
            ObjectDraft(objectType: .idea, title: title, fields: [], tags: [], body: "")
        }
        let first = try agent.createObject(draft: draft("Agent idea"))
        let second = try agent.createObject(draft: draft("Second agent idea"))
        await activity.refresh()
        #expect(activity.unseenCount == 2)
        #expect(activity.notice?.message == "Claude Code created 2 notes")
        #expect(Set(activity.pulses.startedAt.keys) == [first.id, second.id])

        let third = try agent.createObject(draft: draft("Third agent idea"))
        await eventually(within: 10, "the watcher to report the journal") { activity.unseenCount == 3 }
        #expect(activity.pulses.startedAt[third.id] != nil)

        vault.model.selection = .activity
        #expect(activity.unseenCount == 0)
        #expect(activity.notice == nil)
        vault.model.selection = .home
        #expect(activity.unseenCount == 0)
    }

    @Test
    func russianAndEnglishToastsAgreeWithTheirNumbers() throws {
        let russianPath = try #require(Bundle.main.path(forResource: "ru", ofType: "lproj"))
        let russian = try #require(Bundle(path: russianPath))
        let russianLocale = Locale(identifier: "ru")
        func ru(_ key: String, _ arguments: any CVarArg...) -> String {
            String(format: russian.localizedString(forKey: key, value: nil, table: nil), locale: russianLocale, arguments: arguments)
        }
        #expect(ru("%@ changed %lld notes", "Claude", 1) == "Claude изменил 1 заметку")
        #expect(ru("%@ changed %lld notes", "Claude", 3) == "Claude изменил 3 заметки")
        #expect(ru("%@ changed %lld notes", "Claude", 5) == "Claude изменил 5 заметок")
        #expect(ru("%@ changed %lld notes", "Claude", 21) == "Claude изменил 21 заметку")
        #expect(ru("%@ created %lld notes", "Агент", 12) == "Агент создал 12 заметок")
        #expect(ru("%@ moved %lld notes to Trash", "Codex", 2) == "Codex переместил в корзину 2 заметки")
        #expect(ru("%@ made %lld changes", "Claude", 2) == "Claude внёс 2 изменения")
        #expect(ru("%@ made %lld changes", "Claude", 11) == "Claude внёс 11 изменений")
        #expect(ru("%@ created “%@”", "Агент", "Энтропия") == "Агент создал «Энтропия»")
        #expect(ru("%@ moved “%@” to Trash", "Claude", "Шум") == "Claude переместил «Шум» в корзину")
        #expect(ru("An agent") == "Агент")
        #expect(ru("Show") == "Показать")
        #expect(ru("Unseen changes: %lld", 4) == "Новых изменений: 4")

        let englishPath = try #require(Bundle.main.path(forResource: "en", ofType: "lproj"))
        let english = try #require(Bundle(path: englishPath))
        let changed = english.localizedString(forKey: "%@ changed %lld notes", value: nil, table: nil)
        #expect(String(format: changed, locale: Locale(identifier: "en"), "Claude", 1) == "Claude changed 1 note")
        #expect(String(format: changed, locale: Locale(identifier: "en"), "Claude", 2) == "Claude changed 2 notes")
    }
}
