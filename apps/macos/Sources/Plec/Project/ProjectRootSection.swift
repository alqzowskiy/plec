import PlecCore
import SwiftUI

struct ProjectRootSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let memory = model.projectMemory
        if let status = memory.status {
            Section {
                LabeledContent("Code Folder") {
                    VStack(alignment: .trailing, spacing: 8) {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(verbatim: status.root ?? String(localized: "Not chosen"))
                                .textSelection(.enabled)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if let path = status.path, path != status.root {
                                Text(verbatim: path)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                                    .lineLimit(2)
                                    .truncationMode(.middle)
                                    .multilineTextAlignment(.trailing)
                            }
                        }
                        HStack {
                            if status.rootState == .ready, let path = status.path {
                                Button("Show in Finder") {
                                    NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path)
                                }
                            }
                            Button("Choose…") {
                                Task {
                                    await memory.chooseRoot()
                                }
                            }
                            .disabled(model.client == nil)
                        }
                    }
                }
                LabeledContent("Status") {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(ProjectRootDisplay.stateText(status))
                            .multilineTextAlignment(.trailing)
                        if status.notes > 0 {
                            Text(ProjectRootDisplay.staleText(status))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("Project")
            } footer: {
                Text("Agents connected over MCP keep notes about the code in this folder. Plec compares the sources of each note with git to tell which notes are out of date. The folder is stored relative to the space when possible.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
