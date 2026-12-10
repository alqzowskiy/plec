import Foundation
import Observation
import PlecCore

nonisolated enum TeamRoles {
    static let admin = "org:admin"
    static let member = "org:member"
}

nonisolated enum InvitationsLink {
    static let url = URL(string: "plec://invitations")!

    static func matches(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "plec" && url.host()?.lowercased() == "invitations"
    }
}

nonisolated enum EmailList {
    static func addresses(in text: String) -> [String] {
        var found: [String] = []
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",;"))
        for piece in text.components(separatedBy: separators) {
            let address = piece.trimmingCharacters(in: CharacterSet(charactersIn: "<>")).lowercased()
            if !address.isEmpty, !found.contains(address) {
                found.append(address)
            }
        }
        return found
    }

    static func invalid(in addresses: [String]) -> String? {
        addresses.first { !isAddress($0) }
    }

    static func isAddress(_ text: String) -> Bool {
        let parts = text.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty else {
            return false
        }
        let domain = parts[1]
        return domain.contains(".") && !domain.hasPrefix(".") && !domain.hasSuffix(".")
    }
}

@Observable
final class TeamsModel {
    struct Roster: Equatable {
        var members: [MemberRecord] = []
        var invitations: [TeamInvitationRecord] = []
    }

    private(set) var invitations: [InvitationRecord] = []
    private(set) var rosters: [String: Roster] = [:]
    private(set) var problem: String?
    private(set) var working: Set<String> = []

    @ObservationIgnored let account: AccountModel
    @ObservationIgnored var membershipChanged: (() async -> Void)?

    init(account: AccountModel) {
        self.account = account
    }

    var userID: String? {
        account.user?.id
    }

    func roster(of team: TeamRecord) -> Roster {
        rosters[team.id] ?? Roster()
    }

    func isWorking(on id: String) -> Bool {
        working.contains(id)
    }

    func clearProblem() {
        problem = nil
    }

    func clear() {
        invitations = []
        rosters = [:]
        problem = nil
        working = []
    }

    func refresh() async {
        guard account.isSignedIn else {
            clear()
            return
        }
        await refreshInvitations()
        for team in account.teams {
            await loadRoster(of: team)
        }
        let known = Set(account.teams.map(\.id))
        rosters = rosters.filter { known.contains($0.key) }
    }

    func refreshInvitations() async {
        guard account.isSignedIn else {
            invitations = []
            return
        }
        let service = account.service
        do {
            invitations = try await account.authorized { try service.invitations(accessToken: $0) }
        } catch {
            return
        }
    }

    func loadRoster(of team: TeamRecord) async {
        let service = account.service
        let teamID = team.id
        do {
            var roster = Roster()
            roster.members = try await account.authorized {
                try service.teamMembers(accessToken: $0, teamId: teamID)
            }
            if team.role == TeamRoles.admin {
                roster.invitations = try await account.authorized {
                    try service.teamInvitations(accessToken: $0, teamId: teamID)
                }
            }
            rosters[teamID] = roster
        } catch {
            return
        }
    }

    func createTeam(named name: String) async -> TeamRecord? {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            return nil
        }
        let service = account.service
        let created = await perform("new-team") {
            try await self.account.authorized { try service.createTeam(accessToken: $0, name: cleaned) }
        }
        guard let created else {
            return nil
        }
        await membershipDidChange()
        return created
    }

    @discardableResult
    func invite(_ text: String, to team: TeamRecord, role: String = TeamRoles.member) async -> Bool {
        let addresses = EmailList.addresses(in: text)
        guard !addresses.isEmpty else {
            problem = TeamStrings.noAddresses
            return false
        }
        if let invalid = EmailList.invalid(in: addresses) {
            problem = TeamStrings.notAnAddress(invalid)
            return false
        }
        let service = account.service
        let teamID = team.id
        let sent = await perform("invite-\(teamID)") {
            try await self.account.authorized {
                try service.invite(accessToken: $0, teamId: teamID, emails: addresses, role: role)
            }
        }
        guard sent != nil else {
            return false
        }
        await loadRoster(of: team)
        return true
    }

    func revoke(_ invitation: TeamInvitationRecord, in team: TeamRecord) async {
        let service = account.service
        let teamID = team.id
        let invitationID = invitation.id
        let revoked: Void? = await perform(invitationID) {
            try await self.account.authorized {
                try service.revokeInvitation(accessToken: $0, teamId: teamID, invitationId: invitationID)
            }
        }
        if revoked == nil {
            await loadRoster(of: team)
            return
        }
        rosters[teamID]?.invitations.removeAll { $0.id == invitationID }
    }

    @discardableResult
    func accept(_ invitation: InvitationRecord) async -> TeamRecord? {
        let service = account.service
        let invitationID = invitation.id
        let joined = await perform(invitationID) {
            try await self.account.authorized {
                try service.acceptInvitation(accessToken: $0, invitationId: invitationID)
            }
        }
        invitations.removeAll { $0.id == invitationID }
        guard let joined else {
            await refreshInvitations()
            return nil
        }
        await membershipDidChange()
        return joined
    }

    func decline(_ invitation: InvitationRecord) async {
        let service = account.service
        let invitationID = invitation.id
        let declined: Void? = await perform(invitationID) {
            try await self.account.authorized {
                try service.declineInvitation(accessToken: $0, invitationId: invitationID)
            }
        }
        invitations.removeAll { $0.id == invitationID }
        if declined == nil {
            await refreshInvitations()
        }
    }

    func remove(_ member: MemberRecord, from team: TeamRecord) async {
        let service = account.service
        let teamID = team.id
        let userID = member.userId
        let removed: Void? = await perform("member-\(teamID)-\(userID)") {
            try await self.account.authorized {
                try service.removeMember(accessToken: $0, teamId: teamID, userId: userID)
            }
        }
        if removed != nil {
            rosters[teamID]?.members.removeAll { $0.userId == userID }
        }
        await loadRoster(of: team)
    }

    @discardableResult
    func leave(_ team: TeamRecord) async -> Bool {
        let service = account.service
        let teamID = team.id
        let left: Void? = await perform("leave-\(teamID)") {
            try await self.account.authorized { try service.leaveTeam(accessToken: $0, teamId: teamID) }
        }
        guard left != nil else {
            return false
        }
        rosters[teamID] = nil
        await membershipDidChange()
        return true
    }

    func isLastMember(of team: TeamRecord) -> Bool {
        let members = roster(of: team).members
        return members.count == 1 && members.first?.userId == userID
    }

    private func membershipDidChange() async {
        await account.refreshProfile()
        await refresh()
        await membershipChanged?()
    }

    private func perform<Value>(_ id: String, _ call: () async throws -> Value) async -> Value? {
        working.insert(id)
        problem = nil
        defer {
            working.remove(id)
        }
        do {
            return try await call()
        } catch {
            problem = describeSync(error)
            return nil
        }
    }
}
