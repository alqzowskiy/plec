import PlecCore
import SwiftUI

struct ProjectRootBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let memory = model.projectMemory
        if let banner = ProjectRootDisplay.banner(for: memory.status) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "folder.badge.questionmark")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(banner.title)
                        .font(.callout.weight(.semibold))
                    Text(banner.detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Choose Folder…") {
                        Task {
                            await memory.chooseRoot()
                        }
                    }
                    .controlSize(.small)
                    .padding(.top, 4)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .background(
                Color.orange.opacity(0.1),
                in: RoundedRectangle(cornerRadius: Metrics.cornerMedium, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Metrics.cornerMedium, style: .continuous)
                    .strokeBorder(Color.orange.opacity(0.25), lineWidth: 1)
            )
        }
    }
}
