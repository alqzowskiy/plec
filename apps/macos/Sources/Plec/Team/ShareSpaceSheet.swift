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

struct ShareSpaceSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var teamID: String?

    var body: some View {
        ShareSpaceForm(
            spaceName: model.currentSpaceName,
            teams: model.account.teams,
            activity: model.teamSpaces.sharing,
            teamID: $teamID,
            onCreateTeam: { model.account.openTeamPage() },
            onCancel: {
                if model.teamSpaces.sharing.isWorking {
                    model.teamSpaces.cancelSharing()
                } else {
                    model.teamSpaces.resetSharing()
                    dismiss()
                }
            },
            onShare: { team in
                Task {
                    let shared = await model.shareCurrentSpace(with: team)
                    if shared || model.teamSpaces.sharing == .cancelled {
                        dismiss()
                    }
                }
            }
        )
        .interactiveDismissDisabled(model.teamSpaces.sharing.isWorking)
        .onAppear {
            model.teamSpaces.resetSharing()
            teamID = model.account.teams.first?.id
        }
    }
}

struct ShareSpaceForm: View {
    let spaceName: String
    let teams: [TeamRecord]
    let activity: TeamSpacesModel.Activity
    @Binding var teamID: String?
    let onCreateTeam: () -> Void
    let onCancel: () -> Void
    let onShare: (TeamRecord) -> Void

    private var selectedTeam: TeamRecord? {
        teams.first { $0.id == teamID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            TeamSheetHeader(
                symbol: "person.2.fill",
                title: String(localized: "Share “\(spaceName)”"),
                message: String(localized: "Everyone in the team you choose can open this space and edit it with you.")
            )
            if teams.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("You are not in a team yet. Create one on the Plec website, then come back to share this space.")
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Create a Team…", action: onCreateTeam)
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Team")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Picker("Team", selection: $teamID) {
                        ForEach(teams, id: \.id) { team in
                            Text(verbatim: team.name)
                                .tag(Optional(team.id))
                        }
                    }
                    .pickerStyle(.radioGroup)
                    .labelsHidden()
                    .disabled(activity.isWorking)
                    Button("Create a Team…", action: onCreateTeam)
                        .buttonStyle(.link)
                        .font(.callout)
                }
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
                Button("Share") {
                    if let selectedTeam {
                        onShare(selectedTeam)
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selectedTeam == nil || activity.isWorking)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}
