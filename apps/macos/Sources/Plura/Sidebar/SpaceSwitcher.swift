import PluraCore
import SwiftUI

struct SpaceSwitcher: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Menu {
            ForEach(model.spaces, id: \.path) { space in
                Button {
                    Task {
                        await model.switchSpace(to: space)
                    }
                } label: {
                    if space.path == model.vaultPath {
                        Label(space.name, systemImage: "checkmark")
                    } else {
                        Text(space.name)
                    }
                }
                .disabled(!space.isAvailable && space.path != model.vaultPath)
            }
            Divider()
            Button("New Space…") {
                model.isNewSpacePresented = true
            }
            Button("Add Existing Folder…", action: addExistingFolder)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "square.stack.3d.up.fill")
                    .foregroundStyle(.secondary)
                Text(model.currentSpaceName)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .accessibilityLabel("Switch Space")
    }

    private func addExistingFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Use This Folder")
        guard panel.runModal() == .OK, let folder = panel.url else {
            return
        }
        Task {
            await model.addExistingSpace(at: folder.path(percentEncoded: false))
        }
    }
}

struct NewSpaceSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @FocusState private var nameIsFocused: Bool

    private var cleanedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text("New Space")
                        .font(.headline)
                    Text("A space is a separate folder with its own papers, concepts, ideas and boards. Use one per project.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            TextField("", text: $name, prompt: Text("Name"))
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .focused($nameIsFocused)
                .onSubmit(create)
            if !cleanedName.isEmpty {
                Text(newSpaceFolder(name: cleanedName))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("Create", action: create)
                    .keyboardShortcut(.defaultAction)
                    .disabled(cleanedName.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear {
            nameIsFocused = true
        }
    }

    private func create() {
        guard !cleanedName.isEmpty else {
            return
        }
        let chosen = cleanedName
        dismiss()
        Task {
            await model.createSpace(named: chosen)
        }
    }
}
