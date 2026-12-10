import Foundation
import PlecCore
import Testing

@testable import Plec

@Suite
struct TeamsModelTests {
    private struct Fixture {
        let model: TeamsModel
        let account: AccountModel
        let service: FakeSyncAccount
    }

    private static let invitation = InvitationRecord(
        id: "orginv_1",
        teamId: "org_reading",
        teamName: "Reading Group",
        email: TeamFixtures.ada.email,
        role: "org:member",
        inviterName: "Bob",
        createdAt: 1
    )

    private static let bob = MemberRecord(
        userId: "user_bob",
        name: "Bob",
        email: "bob@example.com",
        imageUrl: nil,
        role: "org:member"
    )

    private static let adaMember = MemberRecord(
        userId: TeamFixtures.ada.id,
        name: TeamFixtures.ada.name,
        email: TeamFixtures.ada.email,
        imageUrl: nil,
        role: "org:admin"
    )

    private func fixture(signedIn: Bool = true) async -> Fixture {
        let service = FakeSyncAccount()
        let account = AccountModel(
            service: service,
            store: MemoryTokenStore(),
            opener: { _ in },
            makeState: { "state-1" }
        )
        if signedIn {
            account.signIn()
            await account.handle(url: URL(string: "plec://auth?code=good-code&state=state-1")!)
        }
        return Fixture(model: TeamsModel(account: account), account: account, service: service)
    }

    @Test
    func refreshingLoadsInvitationsAndEveryTeamsPeople() async {
        let fixture = await fixture()
        fixture.service.setInvitations([Self.invitation])
        fixture.service.setRoster([Self.adaMember, Self.bob], of: TeamFixtures.lab.id)
        let sent = TeamInvitationRecord(id: "orginv_9", email: "cy@example.com", role: "org:member", createdAt: 1)
        fixture.service.setSent([sent], of: TeamFixtures.lab.id)
        await fixture.model.refresh()
        #expect(fixture.model.invitations == [Self.invitation])
        #expect(fixture.model.roster(of: TeamFixtures.lab).members == [Self.adaMember, Self.bob])
        #expect(fixture.model.roster(of: TeamFixtures.lab).invitations == [sent])
        #expect(!fixture.model.isLastMember(of: TeamFixtures.lab))
    }

    @Test
    func membersDoNotAskForTheTeamsPendingInvitations() async {
        let fixture = await fixture()
        fixture.service.setTeams([TeamFixtures.reading])
        await fixture.account.refreshProfile()
        await fixture.model.refresh()
        #expect(fixture.service.calls("members:") == ["members:org_reading"])
        #expect(fixture.service.calls("sent:").isEmpty)
    }

    @Test
    func signedOutRefreshCallsNothing() async {
        let fixture = await fixture(signedIn: false)
        await fixture.model.refresh()
        #expect(fixture.service.calls.isEmpty)
        #expect(fixture.model.invitations.isEmpty)
    }

    @Test
    func acceptingJoinsTheTeamAndRefreshesEverything() async {
        let fixture = await fixture()
        fixture.service.setInvitations([Self.invitation])
        var changes = 0
        fixture.model.membershipChanged = { changes += 1 }
        await fixture.model.refreshInvitations()
        let joined = await fixture.model.accept(Self.invitation)
        #expect(joined == TeamRecord(id: "org_reading", name: "Reading Group", role: "org:member"))
        #expect(fixture.model.invitations.isEmpty)
        #expect(fixture.account.teams.map(\.id) == [TeamFixtures.lab.id, "org_reading"])
        #expect(changes == 1)
        #expect(fixture.model.problem == nil)
    }

    @Test
    func decliningRemovesTheInvitation() async {
        let fixture = await fixture()
        fixture.service.setInvitations([Self.invitation])
        await fixture.model.refreshInvitations()
        await fixture.model.decline(Self.invitation)
        #expect(fixture.model.invitations.isEmpty)
        #expect(fixture.service.calls("decline:") == ["decline:orginv_1"])
        #expect(fixture.account.teams == [TeamFixtures.lab])
    }

    @Test
    func anInvitationAnsweredElsewhereExplainsItself() async {
        let fixture = await fixture()
        fixture.service.setInvitations([Self.invitation])
        await fixture.model.refreshInvitations()
        fixture.service.setInvitations([])
        let joined = await fixture.model.accept(Self.invitation)
        #expect(joined == nil)
        #expect(fixture.model.problem == TeamStrings.noLongerThere)
        #expect(fixture.model.invitations.isEmpty)
    }

    @Test
    func creatingATeamNeedsOnlyAName() async {
        let fixture = await fixture()
        #expect(await fixture.model.createTeam(named: "   ") == nil)
        #expect(fixture.service.calls("createTeam").isEmpty)
        let created = await fixture.model.createTeam(named: "  Thesis group ")
        #expect(created?.name == "Thesis group")
        #expect(created?.role == "org:admin")
        #expect(fixture.account.teams.map(\.name) == ["Analytical Lab", "Thesis group"])
        if let created {
            #expect(fixture.model.isLastMember(of: created))
        }
    }

    @Test
    func invitingTakesSeveralAddressesAndRefusesBadOnes() async {
        let fixture = await fixture()
        let sent = await fixture.model.invite("Cy@Example.com, dee@example.com\neve@example.com; cy@example.com", to: TeamFixtures.lab)
        #expect(sent)
        #expect(fixture.service.calls("invite:") == ["invite:org_lab:cy@example.com,dee@example.com,eve@example.com:org:member"])
        #expect(fixture.model.roster(of: TeamFixtures.lab).invitations.map(\.email) == ["cy@example.com", "dee@example.com", "eve@example.com"])

        let refused = await fixture.model.invite("fay@example.com, not-an-address", to: TeamFixtures.lab, role: TeamRoles.admin)
        #expect(!refused)
        #expect(fixture.model.problem == TeamStrings.notAnAddress("not-an-address"))
        #expect(!(await fixture.model.invite("  ", to: TeamFixtures.lab)))
        #expect(fixture.model.problem == TeamStrings.noAddresses)
        #expect(fixture.service.calls("invite:").count == 1)
    }

    @Test
    func revokingAndRemovingUpdateTheRoster() async {
        let fixture = await fixture()
        fixture.service.setRoster([Self.adaMember, Self.bob], of: TeamFixtures.lab.id)
        await fixture.model.invite("cy@example.com", to: TeamFixtures.lab)
        let pending = fixture.model.roster(of: TeamFixtures.lab).invitations
        #expect(pending.count == 1)
        await fixture.model.revoke(pending[0], in: TeamFixtures.lab)
        #expect(fixture.model.roster(of: TeamFixtures.lab).invitations.isEmpty)
        await fixture.model.remove(Self.bob, from: TeamFixtures.lab)
        #expect(fixture.model.roster(of: TeamFixtures.lab).members == [Self.adaMember])
        #expect(fixture.model.isLastMember(of: TeamFixtures.lab))
    }

    @Test
    func leavingDropsTheTeam() async {
        let fixture = await fixture()
        var changes = 0
        fixture.model.membershipChanged = { changes += 1 }
        let left = await fixture.model.leave(TeamFixtures.lab)
        #expect(left)
        #expect(fixture.account.teams.isEmpty)
        #expect(fixture.model.rosters.isEmpty)
        #expect(changes == 1)
    }

    @Test
    func refusalsAreExplainedInPlainWords() async {
        let fixture = await fixture()
        fixture.service.failTeamCalls(with: .Refused(status: 403, message: "Only a team admin can do this"))
        #expect(!(await fixture.model.invite("cy@example.com", to: TeamFixtures.lab)))
        #expect(fixture.model.problem == TeamStrings.adminsOnly)
        fixture.service.failTeamCalls(with: .Refused(status: 409, message: "cy@example.com is already in this team"))
        #expect(!(await fixture.model.invite("cy@example.com", to: TeamFixtures.lab)))
        #expect(fixture.model.problem == "cy@example.com is already in this team")
        fixture.model.clearProblem()
        #expect(fixture.model.problem == nil)
    }

    @Test
    func emailListsAreSplitAndChecked() {
        #expect(EmailList.addresses(in: " a@b.co,\n<C@D.org> ; a@b.co ") == ["a@b.co", "c@d.org"])
        #expect(EmailList.invalid(in: ["a@b.co", "x@y", "@b.co"]) == "x@y")
        #expect(EmailList.isAddress("first.last@sub.example.org"))
        #expect(!EmailList.isAddress("name@.org"))
    }

    @Test
    func theInvitationsLinkIsRecognised() {
        #expect(InvitationsLink.matches(URL(string: "plec://invitations")!))
        #expect(InvitationsLink.matches(URL(string: "PLEC://Invitations?from=email")!))
        #expect(!InvitationsLink.matches(URL(string: "plec://auth?code=1&state=2")!))
        #expect(!InvitationsLink.matches(URL(string: "https://sync.plec.dev/app/invite")!))
    }
}
