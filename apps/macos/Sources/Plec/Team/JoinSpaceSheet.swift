import PlecCore
import SwiftUI

extension SharedSpaceRecord: @retroactive Identifiable {}

struct JoinSpaceSheet: View {
    let space: SharedSpaceRecord
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var folder = ""

    var body: some View {
        JoinSpaceForm(
            space: space,
            folder: folder,
            activity: model.teamSpaces.joining,
            onChooseFolder: chooseFolder,
            onCancel: {
                if model.teamSpaces.joining.isWorking {
                    model.teamSpaces.cancelJoining()
                } else {
                    model.teamSpaces.resetJoining()
                    dismiss()
                }
            },
            onOpen: {
                Task {
                    let opened = await model.openTeamSpace(space, at: folder)
                    if opened || model.teamSpaces.joining == .cancelled {
                        dismiss()
                    }
                }
            }
        )
        .interactiveDismissDisabled(model.teamSpaces.joining.isWorking)
        .task {
            model.teamSpaces.resetJoining()
            folder = await model.defaultFolder(for: space)
        }
    }

    private func chooseFolder() {
        if let chosen = SpaceFolderPicker.chooseFolder() {
            folder = chosen
        }
    }
}

struct JoinSpaceForm: View {
    let space: SharedSpaceRecord
    let folder: String
    let activity: TeamSpacesModel.Activity
    let onChooseFolder: () -> Void
    let onCancel: () -> Void
    let onOpen: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            TeamSheetHeader(
                symbol: "person.2.fill",
                title: String(localized: "Open “\(space.name)”"),
                message: String(localized: "Plec downloads the space into this folder and keeps it in sync with the team.")
            )
            Text("\(space.team.name) · Members: \(Int(space.memberCount))")
                .font(.callout)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 8) {
                Text("Folder")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Image(systemName: "folder")
                        .foregroundStyle(.secondary)
                    Text(verbatim: folder.isEmpty ? " " : folder)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Spacer(minLength: 0)
                    Button("Choose…", action: onChooseFolder)
                        .disabled(activity.isWorking)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    Color.primary.opacity(0.04),
                    in: RoundedRectangle(cornerRadius: Metrics.cornerMedium, style: .continuous)
                )
            }
            TeamActivityFooter(activity: activity)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .disabled(activity == .cancelling)
                Button("Open", action: onOpen)
                    .keyboardShortcut(.defaultAction)
                    .disabled(folder.isEmpty || activity.isWorking)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}
