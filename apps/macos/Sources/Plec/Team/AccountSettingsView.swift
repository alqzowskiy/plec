import PlecCore
import SwiftUI

extension TeamRecord: @retroactive Identifiable {}

struct AccountSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        AccountSettingsForm(account: model.account, teams: model.teams)
            .task(id: model.account.isSignedIn) {
                await model.teams.refresh()
            }
    }
}

private struct PendingRemoval: Identifiable {
    let member: MemberRecord
    let team: TeamRecord

    var id: String {
        "\(team.id)/\(member.userId)"
    }
}

struct AccountSettingsForm: View {
    let account: AccountModel
    let teams: TeamsModel
    @State private var newTeamName = ""
    @State private var invitingTeam: TeamRecord?
    @State private var leavingTeam: TeamRecord?
    @State private var removal: PendingRemoval?

    var body: some View {
        Form {
            switch account.state {
            case .signedIn(let user, let memberships):
                signedIn(user: user, memberships: memberships)
            case .waitingForBrowser:
                waiting
            case .signedOut:
                signedOut(problem: nil)
            case .error(let message):
                signedOut(problem: message)
            }
        }
        .formStyle(.grouped)
        .sheet(item: $invitingTeam) { team in
            InvitePeopleSheet(team: team, teams: teams)
        }
        .confirmationDialog(
            leavingTeam.map { String(localized: "Leave “\($0.name)”?") } ?? "",
            isPresented: Binding(get: { leavingTeam != nil }, set: { if !$0 { leavingTeam = nil } }),
            presenting: leavingTeam
        ) { team in
            Button(LeaveTeamText.action(isLastMember: teams.isLastMember(of: team)), role: .destructive) {
                Task {
                    await teams.leave(team)
                }
            }
        } message: { team in
            Text(LeaveTeamText.message(isLastMember: teams.isLastMember(of: team)))
        }
        .confirmationDialog(
            removal.map { String(localized: "Remove \($0.member.name) from “\($0.team.name)”?") } ?? "",
            isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
            presenting: removal
        ) { pending in
            Button("Remove", role: .destructive) {
                Task {
                    await teams.remove(pending.member, from: pending.team)
                }
            }
        } message: { _ in
            Text("They lose access to the spaces shared with this team. Copies already on their Mac stay there.")
        }
    }

    @ViewBuilder
    private func signedIn(user: UserRecord, memberships: [TeamRecord]) -> some View {
        Section {
            HStack(spacing: 12) {
                MemberAvatar(
                    name: user.name,
                    color: MemberColor.color(hex: nil, userID: user.id),
                    size: 38
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: user.name)
                        .font(.system(size: 13, weight: .semibold))
                    Text(verbatim: user.email)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 0)
                Button("Sign Out") {
                    Task {
                        await account.signOut()
                    }
                }
            }
            .padding(.vertical, 2)
            if let problem = teams.problem {
                ProblemLabel(message: problem)
            }
        }
        if !teams.invitations.isEmpty {
            Section("Invitations") {
                ForEach(teams.invitations, id: \.id) { invitation in
                    InvitationRow(
                        invitation: invitation,
                        isWorking: teams.isWorking(on: invitation.id),
                        onAccept: {
                            Task {
                                await teams.accept(invitation)
                            }
                        },
                        onDecline: {
                            Task {
                                await teams.decline(invitation)
                            }
                        }
                    )
                }
            }
        }
        ForEach(memberships, id: \.id) { team in
            teamSection(team, userID: user.id)
        }
        Section {
            HStack(spacing: 8) {
                TextField("Team name", text: $newTeamName, prompt: Text("Team name"))
                    .labelsHidden()
                    .onSubmit(createTeam)
                Button("Create Team", action: createTeam)
                    .disabled(cleanedTeamName.isEmpty || teams.isWorking(on: "new-team"))
            }
        } header: {
            Text(memberships.isEmpty ? String(localized: "Create a Team") : String(localized: "New Team"))
        } footer: {
            Text("Everyone in a team can open the spaces shared with it. Invite people by email; they join from Plec after signing in with that address.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var cleanedTeamName: String {
        newTeamName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func createTeam() {
        let name = cleanedTeamName
        guard !name.isEmpty else {
            return
        }
        Task {
            if await teams.createTeam(named: name) != nil {
                newTeamName = ""
            }
        }
    }

    private func teamSection(_ team: TeamRecord, userID: String) -> some View {
        let roster = teams.roster(of: team)
        let isAdmin = team.role == TeamRoles.admin
        return Section {
            ForEach(roster.members, id: \.userId) { member in
                MemberRow(
                    member: member,
                    isYou: member.userId == userID,
                    canRemove: isAdmin && member.userId != userID,
                    isWorking: teams.isWorking(on: "member-\(team.id)-\(member.userId)"),
                    onRemove: { removal = PendingRemoval(member: member, team: team) }
                )
            }
            ForEach(roster.invitations, id: \.id) { invitation in
                PendingInvitationRow(
                    invitation: invitation,
                    isWorking: teams.isWorking(on: invitation.id),
                    onRevoke: {
                        Task {
                            await teams.revoke(invitation, in: team)
                        }
                    }
                )
            }
            HStack {
                if isAdmin {
                    Button("Invite People…") {
                        teams.clearProblem()
                        invitingTeam = team
                    }
                }
                Spacer()
                Button("Leave Team…") {
                    leavingTeam = team
                }
                .disabled(teams.isWorking(on: "leave-\(team.id)"))
            }
        } header: {
            HStack {
                Text(verbatim: team.name)
                Spacer()
                Text(TeamRole.title(team.role))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var waiting: some View {
        Section {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text("Finish signing in in your browser.")
                Spacer(minLength: 0)
                Button("Cancel") {
                    account.cancelSignIn()
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func signedOut(problem: String?) -> some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: "person.crop.circle")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(.secondary)
                    .frame(width: 38, height: 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Not signed in")
                        .font(.system(size: 13, weight: .semibold))
                    Text("Sign in to work in a space together with your team.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button("Sign In…") {
                    account.signIn()
                }
                .disabled(account.isWorking)
            }
            .padding(.vertical, 2)
            if let problem {
                ProblemLabel(message: problem)
            }
        } footer: {
            Text("Plec opens your browser to sign in. Spaces you do not share stay only on this Mac, and nothing is sent anywhere until you share one.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

struct ProblemLabel: View {
    let message: String

    var body: some View {
        Label {
            Text(verbatim: message)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        }
        .font(.callout)
    }
}

struct InvitationRow: View {
    let invitation: InvitationRecord
    let isWorking: Bool
    let onAccept: () -> Void
    let onDecline: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: invitation.teamName)
                    .font(.system(size: 13, weight: .medium))
                Text(TeamInvitationText.details(of: invitation))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if isWorking {
                ProgressView()
                    .controlSize(.small)
            }
            Button("Decline", action: onDecline)
                .disabled(isWorking)
            Button("Accept", action: onAccept)
                .disabled(isWorking)
        }
        .padding(.vertical, 2)
    }
}

nonisolated enum LeaveTeamText {
    static func action(isLastMember: Bool) -> String {
        isLastMember ? String(localized: "Leave and Delete Team") : String(localized: "Leave Team")
    }

    static func message(isLastMember: Bool) -> String {
        isLastMember
            ? String(
                localized:
                    "You are the last member. Leaving deletes the team and the spaces shared with it from Plec servers. Your files stay on this Mac."
            )
            : String(
                localized:
                    "You lose access to the spaces shared with this team. Copies already on this Mac stay where they are."
            )
    }
}

nonisolated enum TeamInvitationText {
    static func details(of invitation: InvitationRecord) -> String {
        let role = TeamRole.title(invitation.role)
        if let inviter = invitation.inviterName, !inviter.isEmpty {
            return String(localized: "\(inviter) invited you as \(role)")
        }
        return String(localized: "Invited as \(role)")
    }
}

struct MemberRow: View {
    let member: MemberRecord
    let isYou: Bool
    let canRemove: Bool
    let isWorking: Bool
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            MemberAvatar(
                name: member.name,
                color: MemberColor.color(hex: nil, userID: member.userId),
                size: 24
            )
            VStack(alignment: .leading, spacing: 1) {
                Text(isYou ? String(localized: "\(member.name) (you)") : member.name)
                if let email = member.email, !email.isEmpty {
                    Text(verbatim: email)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
            Text(TeamRole.title(member.role))
                .foregroundStyle(.secondary)
            if canRemove {
                Button("Remove…", action: onRemove)
                    .disabled(isWorking)
            }
        }
    }
}

struct PendingInvitationRow: View {
    let invitation: TeamInvitationRecord
    let isWorking: Bool
    let onRevoke: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "envelope")
                .foregroundStyle(.secondary)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: invitation.email)
                Text("Invited, has not joined yet")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Text(TeamRole.title(invitation.role))
                .foregroundStyle(.secondary)
            Button("Revoke", action: onRevoke)
                .disabled(isWorking)
        }
    }
}

struct InvitePeopleSheet: View {
    let team: TeamRecord
    let teams: TeamsModel
    @Environment(\.dismiss) private var dismiss
    @State private var addresses = ""
    @State private var role = TeamRoles.member

    var body: some View {
        InvitePeopleForm(
            teamName: team.name,
            addresses: $addresses,
            role: $role,
            isWorking: teams.isWorking(on: "invite-\(team.id)"),
            problem: teams.problem,
            onCancel: {
                teams.clearProblem()
                dismiss()
            },
            onSend: {
                Task {
                    if await teams.invite(addresses, to: team, role: role) {
                        dismiss()
                    }
                }
            }
        )
        .onAppear {
            teams.clearProblem()
        }
    }
}

struct InvitePeopleForm: View {
    let teamName: String
    @Binding var addresses: String
    @Binding var role: String
    let isWorking: Bool
    let problem: String?
    let onCancel: () -> Void
    let onSend: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            TeamSheetHeader(
                symbol: "envelope",
                title: String(localized: "Invite People to “\(teamName)”"),
                message: String(localized: "Each person gets an email. They join from Plec after signing in with that address.")
            )
            EmailAddressesField(addresses: $addresses)
            Picker("Role", selection: $role) {
                Text("Member").tag(TeamRoles.member)
                Text("Admin").tag(TeamRoles.admin)
            }
            .pickerStyle(.radioGroup)
            .horizontalRadioGroupLayout()
            Text("Admins can invite and remove people.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let problem {
                ProblemLabel(message: problem)
            }
            HStack {
                if isWorking {
                    ProgressView()
                        .controlSize(.small)
                }
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Send Invitations", action: onSend)
                    .keyboardShortcut(.defaultAction)
                    .disabled(EmailList.addresses(in: addresses).isEmpty || isWorking)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

struct EmailAddressesField: View {
    @Binding var addresses: String

    var body: some View {
        TextField(
            "Email addresses",
            text: $addresses,
            prompt: Text(verbatim: "name@example.com, other@example.com"),
            axis: .vertical
        )
        .lineLimit(2...5)
        .textFieldStyle(.roundedBorder)
    }
}

nonisolated enum TeamRole {
    static func title(_ role: String) -> String {
        switch role {
        case "org:admin": String(localized: "Admin")
        case "org:member": String(localized: "Member")
        default: role
        }
    }
}
