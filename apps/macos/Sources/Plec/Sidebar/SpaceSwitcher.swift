import PlecCore
import SwiftUI

@MainActor
enum SpaceFolderPicker {
    static func chooseFolder() -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Use This Folder")
        guard panel.runModal() == .OK, let folder = panel.url else {
            return nil
        }
        return folder.path(percentEncoded: false)
    }
}

struct SpaceSwitcher: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings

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
            Button("Add Existing Folder…") {
                if let folder = SpaceFolderPicker.chooseFolder() {
                    Task {
                        await model.addExistingSpace(at: folder)
                    }
                }
            }
            if model.canShareCurrentSpace {
                Button("Share Space…") {
                    model.isShareSheetPresented = true
                }
            }
            if !model.teams.invitations.isEmpty {
                Divider()
                Section("Invitations") {
                    ForEach(model.teams.invitations, id: \.id) { invitation in
                        Button {
                            Task {
                                await model.teams.accept(invitation)
                            }
                        } label: {
                            Text("Join “\(invitation.teamName)”")
                            Text(verbatim: TeamInvitationText.details(of: invitation))
                        }
                        .disabled(model.teams.isWorking(on: invitation.id))
                    }
                    Button("Review Invitations…") {
                        model.showAccountSettings()
                        openSettings()
                    }
                }
            }
            if !model.teamSpaces.available.isEmpty {
                Divider()
                Section("Team Spaces") {
                    ForEach(model.teamSpaces.available) { space in
                        Button {
                            model.joiningSpace = space
                        } label: {
                            Text("Open “\(space.name)”…")
                            Text(verbatim: space.team.name)
                        }
                    }
                }
            }
            Divider()
            Button("Settings…") {
                openSettings()
            }
        } label: {
            HStack(spacing: 9) {
                Text(verbatim: String(model.currentSpaceName.prefix(1)).uppercased())
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(
                        Color.accentColor,
                        in: RoundedRectangle(cornerRadius: Metrics.cornerSmall, style: .continuous)
                    )
                Text(model.currentSpaceName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let status = model.sync.status {
                    SyncStatusDot(tone: status.tone, size: 6)
                        .help(status.title)
                }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Palette.textTertiary)
            }
            .padding(.horizontal, 6)
            .frame(height: 32)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel("Switch Space")
    }
}

@Observable
final class SpaceFolderPreview {
    static let delay = Duration.milliseconds(300)

    private(set) var path = ""
    @ObservationIgnored private let resolve: @Sendable (String) -> String

    init(resolve: @escaping @Sendable (String) -> String = { newSpaceFolder(name: $0) }) {
        self.resolve = resolve
    }

    func update(for name: String, after delay: Duration = SpaceFolderPreview.delay) async {
        guard !name.isEmpty else {
            path = ""
            return
        }
        try? await Task.sleep(for: delay)
        guard !Task.isCancelled else {
            return
        }
        let resolve = resolve
        let resolved = await Task.detached(priority: .utility) {
            resolve(name)
        }.value
        guard !Task.isCancelled else {
            return
        }
        path = resolved
    }
}

struct SpaceCreationForm: View {
    @Binding var name: String
    @Binding var preset: SpacePreset
    @Binding var includesStarterData: Bool
    @Binding var projectRoot: String?
    var nameIsFocused: FocusState<Bool>.Binding
    let onSubmit: () -> Void
    @State private var folderPreview = SpaceFolderPreview()

    private var cleanedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("", text: $name, prompt: Text("Name, for example Thesis"))
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .focused(nameIsFocused)
                .onSubmit(onSubmit)
            SpacePresetPicker(preset: $preset)
            PresetTabsPreview(preset: preset)
            switch preset {
            case .research:
                Toggle(isOn: $includesStarterData) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Start with example research notes")
                        Text("Seven research directions, a main hypothesis and two boards. Leave it off for an empty space.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            case .project:
                ProjectFolderRow(projectRoot: $projectRoot)
            case .blank:
                EmptyView()
            }
            Text(verbatim: cleanedName.isEmpty || folderPreview.path.isEmpty ? " " : folderPreview.path)
                .font(.caption)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .task(id: cleanedName) {
            await folderPreview.update(for: cleanedName)
        }
    }
}

struct NewSpaceSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var preset: SpacePreset
    @State private var includesStarterData = false
    @State private var projectRoot: String?
    @FocusState private var nameIsFocused: Bool

    init(preset: SpacePreset = .research) {
        _preset = State(initialValue: preset)
    }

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
                    Text("A space is a separate folder with its own tabs, notes and boards. Use one per project.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            SpaceCreationForm(
                name: $name,
                preset: $preset,
                includesStarterData: $includesStarterData,
                projectRoot: $projectRoot,
                nameIsFocused: $nameIsFocused,
                onSubmit: create
            )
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
        .frame(width: 520)
        .onAppear {
            nameIsFocused = true
        }
    }

    private func create() {
        guard !cleanedName.isEmpty else {
            return
        }
        let chosen = cleanedName
        let starter = includesStarterData
        let preset = preset
        let root = preset == .project ? projectRoot : nil
        dismiss()
        Task {
            await model.createSpace(
                named: chosen,
                preset: preset,
                withStarterData: starter && preset == .research,
                projectRoot: root
            )
        }
    }
}

struct FirstSpaceView: View {
    @Environment(AppModel.self) private var model
    @State private var name = ""
    @State private var preset = SpacePreset.research
    @State private var includesStarterData = false
    @State private var projectRoot: String?
    @FocusState private var nameIsFocused: Bool

    private var cleanedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var existingSpaces: [Space] {
        (model.spaces + model.foundSpaces).filter(\.isAvailable)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                Image("Logo")
                    .resizable()
                    .frame(width: 84, height: 84)
                VStack(spacing: 8) {
                    Text("Create your first space")
                        .font(.system(size: 28, weight: .bold))
                    Text("A space is a folder for one project: its tabs, notes and boards. Everything in Plec lives inside a space, and you can have as many as you like.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 14) {
                    SpaceCreationForm(
                        name: $name,
                        preset: $preset,
                        includesStarterData: $includesStarterData,
                        projectRoot: $projectRoot,
                        nameIsFocused: $nameIsFocused,
                        onSubmit: create
                    )
                    HStack {
                        Button("Open Existing Folder…") {
                            if let folder = SpaceFolderPicker.chooseFolder() {
                                Task {
                                    await model.addExistingSpace(at: folder)
                                }
                            }
                        }
                        Spacer()
                        Button("Create Space", action: create)
                            .buttonStyle(.borderedProminent)
                            .keyboardShortcut(.defaultAction)
                            .disabled(cleanedName.isEmpty)
                    }
                    .controlSize(.large)
                }
                .padding(20)
                .background(
                    Color.primary.opacity(0.04),
                    in: RoundedRectangle(cornerRadius: Metrics.cornerLarge, style: .continuous)
                )
                if !existingSpaces.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Found on this Mac")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .textCase(.uppercase)
                            .tracking(0.4)
                        ForEach(existingSpaces, id: \.path) { space in
                            HStack(spacing: 10) {
                                Image(systemName: "folder")
                                    .foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(verbatim: space.name)
                                    Text(verbatim: space.path)
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer(minLength: 0)
                                Button("Open") {
                                    Task {
                                        await model.addExistingSpace(at: space.path)
                                    }
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 36)
            .padding(.vertical, 44)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
        .background(.background)
        .onAppear {
            nameIsFocused = true
        }
        .task {
            await model.refreshFoundSpaces()
        }
    }

    private func create() {
        guard !cleanedName.isEmpty else {
            return
        }
        let chosen = cleanedName
        let starter = includesStarterData
        let preset = preset
        let root = preset == .project ? projectRoot : nil
        Task {
            await model.createSpace(
                named: chosen,
                preset: preset,
                withStarterData: starter && preset == .research,
                projectRoot: root
            )
        }
    }
}
