import PlecCore
import SwiftUI

struct TeamSheetHeader: View {
    let symbol: String
    let title: String
    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(.secondary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title)
                    .font(.headline)
                Text(verbatim: message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct TransferProgressView: View {
    let progress: TransferProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let fraction = progress.fraction {
                ProgressView(value: fraction)
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
            }
            Text(verbatim: progress.label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }
}

struct TeamActivityFooter: View {
    let activity: TeamSpacesModel.Activity

    var body: some View {
        switch activity {
        case .working(let progress):
            TransferProgressView(progress: progress)
        case .failed(let message):
            Label {
                Text(verbatim: message)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
            }
            .font(.callout)
            .foregroundStyle(.red)
        case .cancelling:
            VStack(alignment: .leading, spacing: 6) {
                ProgressView()
                    .progressViewStyle(.linear)
                Text("Cancelling…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .idle, .finished, .cancelled:
            EmptyView()
        }
    }
}

extension TeamSpacesModel.Activity {
    var isWorking: Bool {
        switch self {
        case .working, .cancelling:
            true
        case .idle, .failed, .finished, .cancelled:
            false
        }
    }
}

enum ShareTeamChoice: Hashable {
    case existing(String)
    case newTeam
}

struct ShareSpaceSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var choice = ShareTeamChoice.newTeam
    @State private var newTeamName = ""
    @State private var addresses = ""

    var body: some View {
        ShareSpaceForm(
            spaceName: model.currentSpaceName,
            teams: model.account.teams,
            activity: model.teamSpaces.sharing,
            choice: $choice,
            newTeamName: $newTeamName,
            addresses: $addresses,
            onCancel: {
                if model.teamSpaces.sharing.isWorking {
                    model.teamSpaces.cancelSharing()
                } else {
                    model.teamSpaces.resetSharing()
                    dismiss()
                }
            },
            onShare: share
        )
        .interactiveDismissDisabled(model.teamSpaces.sharing.isWorking)
        .onAppear {
            model.teamSpaces.resetSharing()
            choice = model.account.teams.first.map { .existing($0.id) } ?? .newTeam
            newTeamName = model.currentSpaceName
        }
    }

    private func share() {
        let target: AppModel.ShareTarget
        switch choice {
        case .existing(let id):
            guard let team = model.account.teams.first(where: { $0.id == id }) else {
                return
            }
            target = .existing(team)
        case .newTeam:
            target = .newTeam(newTeamName)
        }
        let invited = ShareSpaceForm.invites(for: choice, teams: model.account.teams) ? addresses : ""
        Task {
            let attempt = await model.shareCurrentSpace(to: target, inviting: invited)
            if attempt.shared || model.teamSpaces.sharing == .cancelled {
                dismiss()
            } else if let team = attempt.team {
                choice = .existing(team.id)
            }
        }
    }
}

struct ShareSpaceForm: View {
    let spaceName: String
    let teams: [TeamRecord]
    let activity: TeamSpacesModel.Activity
    @Binding var choice: ShareTeamChoice
    @Binding var newTeamName: String
    @Binding var addresses: String
    let onCancel: () -> Void
    let onShare: () -> Void

    static func invites(for choice: ShareTeamChoice, teams: [TeamRecord]) -> Bool {
        switch choice {
        case .newTeam:
            true
        case .existing(let id):
            teams.first { $0.id == id }?.role == TeamRoles.admin
        }
    }

    private var canShare: Bool {
        switch choice {
        case .newTeam:
            !newTeamName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .existing(let id):
            teams.contains { $0.id == id }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            TeamSheetHeader(
                symbol: "person.2.fill",
                title: String(localized: "Share “\(spaceName)”"),
                message: String(localized: "Everyone in the team you choose can open this space and edit it with you.")
            )
            VStack(alignment: .leading, spacing: 8) {
                Text("Team")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.secondary)
                if teams.isEmpty {
                    Text("You are not in a team yet. Plec creates one for this space, with you as its admin.")
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Picker("Team", selection: $choice) {
                        ForEach(teams, id: \.id) { team in
                            Text(verbatim: team.name)
                                .tag(ShareTeamChoice.existing(team.id))
                        }
                        Text("New team")
                            .tag(ShareTeamChoice.newTeam)
                    }
                    .pickerStyle(.radioGroup)
                    .labelsHidden()
                }
                if choice == .newTeam {
                    TextField("Team name", text: $newTeamName, prompt: Text("Team name"))
                        .textFieldStyle(.roundedBorder)
                        .labelsHidden()
                }
            }
            .disabled(activity.isWorking)
            if Self.invites(for: choice, teams: teams) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Invite people (optional)")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.secondary)
                    EmailAddressesField(addresses: $addresses)
                    Text("Each person gets an email and joins from Plec.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .disabled(activity.isWorking)
            }
            Label {
                Text("The space’s content will be stored on Plec servers.")
            } icon: {
                Image(systemName: "server.rack")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            TeamActivityFooter(activity: activity)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .disabled(activity == .cancelling)
                Button(choice == .newTeam ? String(localized: "Create Team and Share") : String(localized: "Share"), action: onShare)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canShare || activity.isWorking)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}
