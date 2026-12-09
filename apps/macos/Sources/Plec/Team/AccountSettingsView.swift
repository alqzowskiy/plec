import PlecCore
import SwiftUI

struct AccountSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        AccountSettingsForm(account: model.account)
    }
}

struct AccountSettingsForm: View {
    let account: AccountModel

    var body: some View {
        Form {
            switch account.state {
            case .signedIn(let user, let teams):
                signedIn(user: user, teams: teams)
            case .waitingForBrowser:
                waiting
            case .signedOut:
                signedOut(problem: nil)
            case .error(let message):
                signedOut(problem: message)
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private func signedIn(user: UserRecord, teams: [TeamRecord]) -> some View {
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
        }
        Section {
            if teams.isEmpty {
                Text("You are not in a team yet.")
                    .foregroundStyle(.secondary)
            }
            ForEach(teams, id: \.id) { team in
                LabeledContent {
                    Text(TeamRole.title(team.role))
                        .foregroundStyle(.secondary)
                } label: {
                    Text(verbatim: team.name)
                }
            }
            HStack {
                Spacer()
                Button("Manage Teams…") {
                    account.openTeamPage()
                }
            }
        } header: {
            Text("Teams")
        } footer: {
            Text("Create teams and invite people on the Plec website. Everyone in a team can open the spaces shared with it.")
                .font(.callout)
                .foregroundStyle(.secondary)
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
                Label {
                    Text(verbatim: problem)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                .font(.callout)
            }
        } footer: {
            Text("Plec opens your browser to sign in. Spaces you do not share stay only on this Mac, and nothing is sent anywhere until you share one.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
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
