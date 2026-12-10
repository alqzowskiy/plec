import Foundation
import PlecCore
import Testing

@testable import Plec

@Suite
struct SyncSessionModelTests {
    private static let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private static let link = LinkRecord(server: "https://sync.example.test", spaceId: "space-thesis", userId: TeamFixtures.ada.id)

    private struct Fixture {
        let model: SyncSessionModel
        let account: AccountModel
        let spaces: FakeSyncSpaces
        let starter: FakeSessionStarter
        let workspace: Workspace
    }

    private func fixture(signedIn: Bool = true, linked: Bool = true) async throws -> Fixture {
        let account = AccountModel(
            service: FakeSyncAccount(),
            store: MemoryTokenStore(),
            opener: { _ in },
            makeState: { "state-1" }
        )
        if signedIn {
            account.signIn()
            await account.handle(url: URL(string: "plec://auth?code=good-code&state=state-1")!)
        }
        let spaces = FakeSyncSpaces()
        let teamSpaces = TeamSpacesModel(account: account, clientID: "client-1", service: { spaces })
        let starter = FakeSessionStarter()
        let link = linked ? Self.link : nil
        let model = SyncSessionModel(
            account: account,
            teamSpaces: teamSpaces,
            starter: { try starter.start(workspace: $0, clientID: $1, user: $2, tokens: $3, observer: $4) },
            linkReader: { _ in link },
            now: { Self.start }
        )
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "plec-team-session-\(UUID().uuidString)", directoryHint: .isDirectory)
        let workspace = try Workspace.open(
            path: folder.path(percentEncoded: false),
            language: .english,
            seedsStarterData: false
        )
        return Fixture(model: model, account: account, spaces: spaces, starter: starter, workspace: workspace)
    }

    private func eventually(_ what: String, _ condition: () -> Bool) async {
        for _ in 0..<300 {
            if condition() {
                return
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("timed out waiting for \(what)")
    }

    private func member(_ id: String, _ name: String) -> MemberRecord {
        MemberRecord(userId: id, name: name, email: nil, imageUrl: nil, role: "org:member")
    }

    private func presence(
        _ id: String,
        _ name: String,
        client: String,
        viewing objectID: String? = nil,
        editing: Bool = false
    ) -> PresenceRecord {
        PresenceRecord(
            clientId: client,
            userId: id,
            name: name,
            color: MemberColor.hex(for: id),
            objectId: objectID,
            editing: editing
        )
    }

    @Test
    func viewersAreGroupedByWhatTheyLookAtWithoutMe() async throws {
        let fixture = try await fixture()
        await fixture.model.open(workspace: fixture.workspace, path: "/tmp/space")
        let observer = try #require(fixture.starter.lastObserver)
        observer.presenceChanged(members: [
            presence(TeamFixtures.ada.id, "Ada Lovelace", client: "client-1", viewing: "o1"),
            presence("user_eve", "Eve", client: "eve-mac", viewing: "o1"),
            presence("user_bob", "Bob", client: "bob-mac", viewing: "o1", editing: true),
            presence("user_bob", "Bob", client: "bob-ipad", viewing: "o1"),
            presence("user_cy", "Cy", client: "cy-mac", viewing: PresenceTarget.board("Boards/Plan.canvas")),
            presence("user_dan", "Dan", client: "dan-mac"),
        ])
        await eventually("viewers to arrive") { !fixture.model.viewersByObject.isEmpty }
        let onNote = fixture.model.viewers(of: "o1")
        #expect(onNote.map(\.id) == ["user_bob", "user_eve"])
        #expect(onNote.map(\.isEditing) == [true, false])
        #expect(ObjectViewer.summary(of: onNote) == "Bob is editing, Eve is viewing")
        #expect(fixture.model.viewers(ofBoard: "Boards/Plan.canvas").map(\.name) == ["Cy"])
        #expect(fixture.model.viewers(of: "o2").isEmpty)
        #expect(Set(fixture.model.viewersByObject.keys) == ["o1", "board:Boards/Plan.canvas"])
        fixture.model.close()
        #expect(fixture.model.viewersByObject.isEmpty)
    }

    @Test
    func typingMarksMeAsEditingUntilIPause() async throws {
        let fixture = try await fixture()
        let link = Self.link
        let spaces = fixture.spaces
        let starter = fixture.starter
        let model = SyncSessionModel(
            account: fixture.account,
            teamSpaces: TeamSpacesModel(account: fixture.account, clientID: "client-1", service: { spaces }),
            starter: { try starter.start(workspace: $0, clientID: $1, user: $2, tokens: $3, observer: $4) },
            linkReader: { _ in link },
            editingWindow: .milliseconds(150)
        )
        model.noteEditing()
        await model.open(workspace: fixture.workspace, path: "/tmp/space")
        let session = try #require(fixture.starter.lastSession)
        model.noteEditing()
        #expect(session.editing.isEmpty)
        model.setViewing("o1")
        model.noteEditing()
        model.noteEditing()
        #expect(session.editing == [true])
        await eventually("editing to end after a pause") { session.editing == [true, false] }
        model.noteEditing()
        model.setViewing("o2")
        model.noteEditing()
        #expect(session.viewing == ["o1", "o2"])
        #expect(session.editing == [true, false, true, true])
        model.stopEditing()
        #expect(session.editing == [true, false, true, true, false])
        model.close()
    }

    @Test
    func aNewSessionStartsWithWhatIAmViewing() async throws {
        let fixture = try await fixture()
        fixture.model.setViewing(PresenceTarget.board("Boards/Plan.canvas"))
        await fixture.model.open(workspace: fixture.workspace, path: "/tmp/space")
        let session = try #require(fixture.starter.lastSession)
        #expect(session.viewing == ["board:Boards/Plan.canvas"])
        fixture.model.close()
    }

    @Test
    func anUnsharedSpaceStartsNoSession() async throws {
        let fixture = try await fixture(linked: false)
        await fixture.model.open(workspace: fixture.workspace, path: "/tmp/space")
        #expect(fixture.starter.log.isEmpty)
        #expect(fixture.model.link == nil)
        #expect(fixture.model.status == nil)
        #expect(fixture.model.avatars.isEmpty)
        #expect(fixture.spaces.calls.isEmpty)
    }

    @Test
    func aSharedSpaceWaitsForSignIn() async throws {
        let fixture = try await fixture(signedIn: false)
        await fixture.model.open(workspace: fixture.workspace, path: "/tmp/space")
        #expect(fixture.starter.log.isEmpty)
        #expect(fixture.model.link == Self.link)
        #expect(fixture.model.status == .signedOut)
        #expect(fixture.model.status?.needsSignIn == true)
    }

    @Test
    func aSharedSpaceStartsASessionWithThisDevicesIdentity() async throws {
        let fixture = try await fixture()
        fixture.spaces.setMembers([member(TeamFixtures.ada.id, "Ada Lovelace"), member("user_bob", "Bob Babbage")])
        await fixture.model.open(workspace: fixture.workspace, path: "/tmp/space")
        #expect(fixture.starter.log == ["start"])
        let started = try #require(fixture.starter.lastStart)
        #expect(started.clientID == "client-1")
        #expect(started.user.userId == TeamFixtures.ada.id)
        #expect(started.user.name == TeamFixtures.ada.name)
        #expect(started.user.color == MemberColor.hex(for: TeamFixtures.ada.id))
        #expect(fixture.model.status == .connecting)
        await eventually("the team members") { fixture.model.members.count == 2 }
        #expect(fixture.spaces.calls == ["members:space-thesis"])
    }

    @Test
    func statusFollowsTheSession() async throws {
        let fixture = try await fixture()
        await fixture.model.open(workspace: fixture.workspace, path: "/tmp/space")
        let observer = try #require(fixture.starter.lastObserver)
        observer.statusChanged(status: .syncing(pending: 3))
        await eventually("syncing") { fixture.model.status == .syncing(3) }
        observer.statusChanged(status: .synced)
        await eventually("synced") { fixture.model.status == .synced }
        observer.statusChanged(status: .offline)
        await eventually("offline") { fixture.model.status == .offline }
        observer.statusChanged(status: .error(message: "Sign in again"))
        await eventually("an error") { fixture.model.status == .error("Sign in again") }
        #expect(fixture.model.status?.needsSignIn == true)
        observer.statusChanged(status: .error(message: "This space is no longer shared with you"))
        await eventually("another error") {
            fixture.model.status == .error("This space is no longer shared with you")
        }
        #expect(fixture.model.status?.needsSignIn == false)
    }

    @Test
    func presenceShowsOthersOnlineFirstThenTheRestOfTheTeam() async throws {
        let fixture = try await fixture()
        fixture.spaces.setMembers([
            member(TeamFixtures.ada.id, "Ada Lovelace"),
            member("user_gus", "Gus"),
            member("user_bob", "Bob"),
            member("user_fay", "Fay"),
            member("user_cy", "Cy"),
            member("user_eve", "Eve"),
            member("user_dan", "Dan"),
        ])
        await fixture.model.open(workspace: fixture.workspace, path: "/tmp/space")
        await eventually("the team members") { fixture.model.members.count == 7 }
        let observer = try #require(fixture.starter.lastObserver)
        observer.presenceChanged(members: [
            presence("user_eve", "Eve", client: "e1"),
            presence("user_bob", "Bob", client: "b1"),
            presence("user_bob", "Bob", client: "b2"),
            presence(TeamFixtures.ada.id, "Ada Lovelace", client: "a1"),
        ])
        await eventually("presence") { fixture.model.online.count == 4 }
        #expect(fixture.model.avatars.map(\.id) == ["user_bob", "user_eve", "user_cy", "user_dan", "user_fay", "user_gus"])
        #expect(fixture.model.avatars.map(\.isOnline) == [true, true, false, false, false, false])
        #expect(fixture.model.visibleAvatars.map(\.id) == ["user_bob", "user_eve", "user_cy", "user_dan", "user_fay"])
        #expect(fixture.model.overflowCount == 1)
        #expect(fixture.model.onlineCount == 2)
    }

    @Test
    func remoteChangesPulseTheirObjects() async throws {
        let fixture = try await fixture()
        var reported: [[String]] = []
        fixture.model.remoteObjectsChanged = { reported.append($0) }
        await fixture.model.open(workspace: fixture.workspace, path: "/tmp/space")
        let observer = try #require(fixture.starter.lastObserver)
        observer.remoteObjectsChanged(objectIds: ["o1", "o2"])
        await eventually("a pulse") { fixture.model.pulse != nil }
        #expect(fixture.model.pulse == GraphPulse(ids: ["o1", "o2"], startedAt: Self.start))
        #expect(reported == [["o1", "o2"]])
        observer.problemsReported(problems: ["Ideas/Broken.md could not be read"])
        await eventually("a problem") { !fixture.model.problems.isEmpty }
        #expect(fixture.model.problems == ["Ideas/Broken.md could not be read"])
    }

    @Test
    func thePulseFadesAndStaysStillWithReduceMotion() {
        let pulse = GraphPulse(ids: ["o1"], startedAt: Self.start)
        #expect(pulse.progress(at: Self.start, reduceMotion: false) == 0)
        let halfway = pulse.progress(at: Self.start.addingTimeInterval(GraphPulse.duration / 2), reduceMotion: false)
        #expect(abs((halfway ?? 0) - 0.5) < 0.001)
        #expect(pulse.progress(at: Self.start.addingTimeInterval(GraphPulse.duration + 0.1), reduceMotion: false) == nil)
        #expect(pulse.progress(at: Self.start.addingTimeInterval(0.5), reduceMotion: true) == nil)
    }

    @Test
    func closingStopsTheSessionAndIgnoresLateEvents() async throws {
        let fixture = try await fixture()
        await fixture.model.open(workspace: fixture.workspace, path: "/tmp/space")
        let observer = try #require(fixture.starter.lastObserver)
        fixture.model.close()
        await eventually("the session to stop") { fixture.starter.log == ["start", "stop"] }
        #expect(fixture.model.status == nil)
        #expect(fixture.model.link == nil)
        observer.statusChanged(status: .synced)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(fixture.model.status == nil)
    }

    @Test
    func reopeningWaitsForTheOldSessionToStop() async throws {
        let fixture = try await fixture()
        fixture.starter.slowStop(by: 0.2)
        await fixture.model.open(workspace: fixture.workspace, path: "/tmp/space")
        fixture.model.close()
        await fixture.model.open(workspace: fixture.workspace, path: "/tmp/space")
        #expect(fixture.starter.log == ["start", "stop", "start"])
        fixture.model.stopNow()
        #expect(fixture.starter.log == ["start", "stop", "start", "stop"])
    }

    @Test
    func viewingIsPassedToTheSession() async throws {
        let fixture = try await fixture()
        await fixture.model.open(workspace: fixture.workspace, path: "/tmp/space")
        fixture.model.setViewing("o1")
        fixture.model.setViewing(nil)
        #expect(fixture.starter.lastSession?.viewing == ["o1", nil])
    }

    @Test
    func aSessionThatCannotStartSaysWhy() async throws {
        let fixture = try await fixture()
        fixture.starter.fail(with: .Storage(message: "The disk is full"))
        await fixture.model.open(workspace: fixture.workspace, path: "/tmp/space")
        #expect(fixture.model.status == .error("The disk is full"))
    }

    @Test
    func everyStatusExplainsItself() {
        let statuses: [SyncDisplayStatus] = [
            .connecting, .offline, .syncing(4), .synced, .signedOut, .error("Sign in again"),
        ]
        for status in statuses {
            #expect(!status.title.isEmpty)
            #expect(!status.explanation.isEmpty)
        }
        #expect(SyncDisplayStatus.synced.tone == .synced)
        #expect(SyncDisplayStatus.syncing(1).tone == .syncing)
        #expect(SyncDisplayStatus.offline.tone == .quiet)
        #expect(SyncDisplayStatus.connecting.tone == .quiet)
        #expect(SyncDisplayStatus.signedOut.tone == .quiet)
        #expect(SyncDisplayStatus.error("x").tone == .failed)
        #expect(SyncDisplayStatus(.syncing(pending: 7)) == .syncing(7))
        #expect(SyncDisplayStatus(.error(message: "x")) == .error("x"))
        #expect(SyncDisplayStatus.syncing(7).title != SyncDisplayStatus.syncing(1).title)
    }
}
