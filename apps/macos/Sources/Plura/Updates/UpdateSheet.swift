import PluraCore
import SwiftUI

struct ReleaseNotesView: View {
    let sections: [ChangelogSection]

    static func title(for section: String) -> String {
        switch section.lowercased() {
        case "added": String(localized: "Added")
        case "changed": String(localized: "Changed")
        case "fixed": String(localized: "Fixed")
        case "removed": String(localized: "Removed")
        case "deprecated": String(localized: "Deprecated")
        case "security": String(localized: "Security")
        default: section
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
                VStack(alignment: .leading, spacing: 6) {
                    if !section.title.isEmpty {
                        Text(Self.title(for: section.title))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .textCase(.uppercase)
                            .tracking(0.4)
                    }
                    ForEach(Array(section.items.enumerated()), id: \.offset) { _, item in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Circle()
                                .fill(.tertiary)
                                .frame(width: 4, height: 4)
                                .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 4 }
                            Text(LocalizedStringKey(item))
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct UpdateSheet: View {
    let updates: UpdateModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch updates.phase {
            case .idle, .checking:
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Checking for updates…")
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 18)
                closeRow
            case .upToDate:
                message(
                    symbol: "checkmark.circle.fill",
                    tint: .green,
                    title: String(localized: "Plura is up to date"),
                    detail: String(localized: "Version \(updates.currentVersion) is the newest one.")
                )
                closeRow
            case .failed(let reason):
                message(
                    symbol: "exclamationmark.triangle.fill",
                    tint: .orange,
                    title: String(localized: "The update check did not work"),
                    detail: reason
                )
                closeRow
            case .available(let release):
                offer(release, isDownloading: false)
            case .downloading(let release):
                offer(release, isDownloading: true)
            }
        }
        .padding(22)
        .frame(width: 480)
    }

    private var closeRow: some View {
        HStack {
            Spacer()
            Button("Close") {
                updates.dismiss()
            }
            .keyboardShortcut(.defaultAction)
        }
    }

    private func message(symbol: String, tint: Color, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.title)
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func offer(_ release: ReleaseInfo, isDownloading: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .frame(width: 52, height: 52)
            VStack(alignment: .leading, spacing: 3) {
                Text("Plura \(release.version) is available")
                    .font(.headline)
                Text("You have version \(updates.currentVersion).")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        if !release.sections.isEmpty {
            ScrollView {
                ReleaseNotesView(sections: release.sections)
                    .padding(14)
            }
            .frame(maxHeight: 240)
            .background(
                Color.primary.opacity(0.04),
                in: RoundedRectangle(cornerRadius: Metrics.cornerMedium, style: .continuous)
            )
        }
        if !UpdateInstaller.canReplaceRunningApp {
            Text("Plura cannot replace itself where it is now. Move it to the Applications folder, or download the new version from the release page.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            if isDownloading {
                ProgressView()
                    .controlSize(.small)
                Text("Downloading…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                Button("Release Page") {
                    updates.openReleasePage()
                }
            }
            Spacer()
            Button("Later") {
                updates.dismiss()
            }
            .keyboardShortcut(.cancelAction)
            .disabled(isDownloading)
            Button("Install and Relaunch") {
                Task {
                    await updates.install()
                }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(isDownloading)
        }
    }
}
