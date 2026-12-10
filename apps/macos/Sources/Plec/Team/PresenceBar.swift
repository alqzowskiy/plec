import SwiftUI

struct PresenceBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let status = model.sync.status {
            PresenceBarContent(
                avatars: model.sync.visibleAvatars,
                overflow: model.sync.overflowCount,
                status: status,
                problems: model.sync.problems,
                onInvite: invite,
                onSignIn: { model.account.signIn() }
            )
        }
    }

    private var invite: (() -> Void)? {
        guard let team = model.currentSpaceTeam, team.role == TeamRoles.admin else {
            return nil
        }
        return {
            model.teams.clearProblem()
            model.invitingTeam = team
        }
    }
}

struct PresenceBarContent: View {
    let avatars: [PresenceAvatar]
    let overflow: Int
    let status: SyncDisplayStatus
    let problems: [String]
    let onInvite: (() -> Void)?
    let onSignIn: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if !avatars.isEmpty {
                HStack(spacing: -5) {
                    ForEach(avatars) { avatar in
                        MemberAvatar(
                            name: avatar.name,
                            color: MemberColor.color(hex: avatar.colorHex, userID: avatar.id),
                            size: 20,
                            isDimmed: !avatar.isOnline
                        )
                        .padding(1.5)
                        .background(Circle().fill(Palette.sunken))
                        .help(avatar.isOnline ? String(localized: "\(avatar.name) is online") : avatar.name)
                    }
                }
                if overflow > 0 {
                    Text(verbatim: "+\(overflow)")
                        .font(.system(size: 11, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Palette.textSecondary)
                }
                Rectangle()
                    .fill(Palette.line)
                    .frame(width: 1, height: 14)
                    .accessibilityHidden(true)
            }
            SyncStatusButton(status: status, problems: problems, onSignIn: onSignIn)
            if let onInvite {
                Rectangle()
                    .fill(Palette.line)
                    .frame(width: 1, height: 14)
                    .accessibilityHidden(true)
                Button(action: onInvite) {
                    Text("Invite…")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.textSecondary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .glassSurface(in: Capsule())
    }
}
