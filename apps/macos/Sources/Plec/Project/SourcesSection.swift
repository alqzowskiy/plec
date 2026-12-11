import PlecCore
import SwiftUI

struct SourcesSection: View {
    let objectID: String
    var beforeMarking: () async -> Void = {}
    @Environment(AppModel.self) private var model

    var body: some View {
        let memory = model.projectMemory
        if let staleness = memory.staleness(of: objectID) {
            let section = SourcesSectionModel(staleness: staleness, status: memory.status)
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Sources")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.textSecondary)
                    if let caption = section.caption {
                        Text(caption)
                            .font(.caption)
                            .foregroundStyle(Palette.textTertiary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Button {
                        Task {
                            await beforeMarking()
                            await memory.markVerified(objectID)
                        }
                    } label: {
                        Label("Mark as Checked", systemImage: "checkmark.seal")
                            .font(.callout)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(section.canMarkChecked ? Palette.textSecondary : Palette.textTertiary)
                    .disabled(!section.canMarkChecked || memory.markingIDs.contains(objectID))
                    .help(section.markHelp)
                }
                if section.rows.isEmpty {
                    Text("Add paths to the Sources field so Plec can tell when this note goes out of date.")
                        .font(.callout)
                        .foregroundStyle(Palette.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(section.rows) { row in
                    SourceRow(row: row, folder: memory.status?.path)
                }
            }
            .padding(.top, 28)
        }
    }
}

struct SourceRow: View {
    let row: SourcesSectionModel.Row
    let folder: String?

    private var fileURL: URL? {
        guard let folder, !row.isPattern, row.state != .missing else {
            return nil
        }
        return URL(filePath: folder, directoryHint: .isDirectory).appending(path: row.path)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 7) {
                Image(systemName: row.symbolName)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.textTertiary)
                    .frame(width: 14)
                Text(verbatim: row.path)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(row.state == .missing ? Palette.textTertiary : Palette.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
                switch row.state {
                case .changed:
                    Text("Changed")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.orange)
                case .missing:
                    Text("Not found")
                        .font(.caption)
                        .foregroundStyle(Palette.textTertiary)
                case .unchanged, .unknown:
                    EmptyView()
                }
            }
            ForEach(row.changedFiles, id: \.self) { file in
                Text(verbatim: file)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Color.orange)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.leading, 21)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .contextMenu {
            if let fileURL {
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([fileURL])
                }
            }
        }
    }
}
