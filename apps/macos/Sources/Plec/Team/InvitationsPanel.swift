import PlecCore
import SwiftUI

struct InvitationsPanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if !model.teams.invitations.isEmpty {
            InvitationsPanelContent(
                invitations: model.teams.invitations,
                isWorking: { model.teams.isWorking(on: $0.id) },
                onAccept: { invitation in
                    Task {
                        await model.teams.accept(invitation)
                    }
                },
                onDecline: { invitation in
                    Task {
                        await model.teams.decline(invitation)
                    }
                }
            )
        }
    }
}

struct InvitationsPanelContent: View {
    let invitations: [InvitationRecord]
    let isWorking: (InvitationRecord) -> Bool
    let onAccept: (InvitationRecord) -> Void
    let onDecline: (InvitationRecord) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            PanelHeader(title: String(localized: "Invitations"))
            ForEach(invitations, id: \.id) { invitation in
                VStack(alignment: .leading, spacing: 6) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: invitation.teamName)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Palette.textPrimary)
                        Text(verbatim: TeamInvitationText.details(of: invitation))
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.textSecondary)
                    }
                    HStack(spacing: 8) {
                        Button("Accept") {
                            onAccept(invitation)
                        }
                        Button("Decline") {
                            onDecline(invitation)
                        }
                        if isWorking(invitation) {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                    .controlSize(.small)
                    .disabled(isWorking(invitation))
                }
                .padding(.vertical, 4)
            }
        }
    }
}
