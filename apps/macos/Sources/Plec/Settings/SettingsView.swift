import PlecCore
import SwiftUI

enum SettingsTab: Hashable {
    case general
    case spaces
    case tabs
    case agents
    case account
    case capture
}

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.settingsTab) {
            Tab("General", systemImage: "gearshape", value: SettingsTab.general) {
                GeneralSettingsView()
            }
            Tab("Spaces", systemImage: "square.stack.3d.up", value: SettingsTab.spaces) {
                VaultSettingsView()
            }
            Tab("Tabs", systemImage: "sidebar.squares.left", value: SettingsTab.tabs) {
                TabsSettingsView()
            }
            Tab("Agents", systemImage: "cable.connector", value: SettingsTab.agents) {
                AgentSettingsView()
            }
            Tab("Account", systemImage: "person.crop.circle", value: SettingsTab.account) {
                AccountSettingsView()
            }
            Tab(CaptureStrings.Settings.tab, systemImage: "tray.and.arrow.down", value: SettingsTab.capture) {
                CaptureSettingsView()
            }
        }
        .frame(width: 560)
        .scenePadding()
    }
}

struct GeneralSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(UpdateModel.self) private var updates
    @Environment(\.openWindow) private var openWindow
    @AppStorage(AppearancePreference.key) private var appearance = AppearanceMode.dark.rawValue

    var body: some View {
        @Bindable var updates = updates
        Form {
            Section {
                LabeledContent("Version") {
                    Text(verbatim: updates.currentVersion)
                        .monospacedDigit()
                        .textSelection(.enabled)
                }
                Toggle("Check for updates automatically", isOn: $updates.checksAutomatically)
                LabeledContent("Updates") {
                    HStack {
                        Button("What’s New") {
                            openWindow(id: WindowIdentifier.whatsNew)
                        }
                        Button("Check Now") {
                            Task {
                                await updates.checkNow()
                            }
                        }
                        .disabled(updates.isBusy)
                    }
                }
            } footer: {
                Text("Checking asks GitHub once a day whether a newer release exists. Nothing about you or your vault is sent. Besides importing papers from arXiv and doi.org, this is the only network use.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Section {
                Picker("Appearance", selection: $appearance) {
                    ForEach(AppearanceMode.allCases) { mode in
                        Text(mode.title).tag(mode.rawValue)
                    }
                }
                .onChange(of: appearance) { _, value in
                    AppearancePreference.apply(AppearanceMode(rawValue: value) ?? .dark)
                }
                LabeledContent("Welcome tour") {
                    Button("Show Again") {
                        model.isOnboardingPresented = true
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct VaultSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var isRebuilding = false
    @State private var rebuildSummary: String?

    var body: some View {
        Form {
            Section("Spaces") {
                ForEach(model.spaces, id: \.path) { space in
                    SpaceSettingsRow(space: space)
                }
                HStack {
                    Spacer()
                    Button("Add Existing Folder…", action: chooseFolder)
                    Button("New Space…") {
                        model.isNewSpacePresented = true
                    }
                }
            }
            Section {
                LabeledContent("Folder") {
                    VStack(alignment: .trailing, spacing: 8) {
                        Text(model.vaultPath)
                            .textSelection(.enabled)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .multilineTextAlignment(.trailing)
                        HStack {
                            Button("Show in Finder") {
                                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: model.vaultPath)
                            }
                        }
                    }
                }
            } footer: {
                Text("Your knowledge base is a folder of plain Markdown and JSON Canvas files. You can keep it in iCloud Drive, Dropbox or a git repository, and open it in Obsidian.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            ProjectRootSection()
            Section {
                LabeledContent("Index") {
                    HStack {
                        if isRebuilding {
                            ProgressView()
                                .controlSize(.small)
                        } else if let rebuildSummary {
                            Text(rebuildSummary)
                                .foregroundStyle(.secondary)
                        }
                        Button("Rebuild Index", action: rebuildIndex)
                            .disabled(isRebuilding || model.client == nil)
                    }
                }
            } footer: {
                Text("The index is a cache of search data and links. It is rebuilt from your files and never holds anything the files do not.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func chooseFolder() {
        guard let folder = SpaceFolderPicker.chooseFolder() else {
            return
        }
        rebuildSummary = nil
        Task {
            await model.addExistingSpace(at: folder)
        }
    }

    private func rebuildIndex() {
        guard let client = model.client else {
            return
        }
        isRebuilding = true
        Task {
            do {
                let (counts, typeCounts) = try await client.perform { (try $0.rebuildIndex(), try $0.typeCounts()) }
                let objects = typeCounts.reduce(0) { $0 + $1.count }
                rebuildSummary = String(localized: "Objects: \(Int(objects)), boards: \(Int(counts.boards))")
            } catch {
                rebuildSummary = describe(error)
            }
            isRebuilding = false
        }
    }
}

struct SpaceSettingsRow: View {
    let space: Space
    @Environment(AppModel.self) private var model

    private var isCurrent: Bool {
        space.path == model.vaultPath
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: isCurrent ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(isCurrent ? Color.accentColor : Color.secondary.opacity(0.5))
            VStack(alignment: .leading, spacing: 1) {
                Text(space.name)
                Text(space.path)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
            if !space.isAvailable {
                Text("Folder is missing")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            if !isCurrent {
                Button("Open") {
                    Task {
                        await model.switchSpace(to: space)
                    }
                }
                Button("Remove from List") {
                    Task {
                        await model.forget(space)
                    }
                }
            }
        }
        .controlSize(.small)
    }
}

extension AgentClient {
    var brand: AgentBrand {
        switch self {
        case .claudeDesktop, .claudeCode: .claude
        case .codex: .openai
        case .geminiCli: .googlegemini
        case .cursor: .cursor
        case .visualStudioCode: .githubcopilot
        case .windsurf: .windsurf
        }
    }
}

struct AgentSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var statuses: [AgentStatus] = []
    @State private var plan: ConnectionPlan?
    @State private var outcome: String?
    @State private var failure: String?
    @State private var copiedClient: AgentClient?

    private var helperPath: String {
        AppEnvironment.bundledServerPath
    }

    var body: some View {
        Form {
            Section {
                ForEach(statuses, id: \.client) { status in
                    AgentRow(
                        status: status,
                        wasCopied: copiedClient == status.client,
                        onConnect: { reviewConnection(for: status) },
                        onCopy: { copyConfiguration(for: status.client) }
                    )
                }
                if let outcome {
                    Label(outcome, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.callout)
                }
                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .font(.callout)
                }
            } footer: {
                Text("Plec has no built-in AI. Connecting lets an agent read and edit your spaces through the bundled MCP server. The agent starts in the space that is open here, names the space in every answer and switches to another one when you ask. Plec shows the exact change to the agent's settings file and saves a backup first. Restart the agent afterwards. For any other MCP client, copy the configuration and paste it into its settings.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .task(id: model.vaultPath) {
            await refreshStatuses()
        }
        .sheet(item: $plan) { plan in
            ConnectionReviewSheet(plan: plan, clientName: name(of: plan.client)) {
                apply(plan)
            }
        }
    }

    private func name(of client: AgentClient) -> String {
        statuses.first { $0.client == client }?.name ?? ""
    }

    private func refreshStatuses() async {
        let helperPath = helperPath
        statuses = await Task.detached {
            agentStatuses(helperPath: helperPath)
        }.value
    }

    private func reviewConnection(for status: AgentStatus) {
        outcome = nil
        failure = nil
        do {
            plan = try planAgentConnection(client: status.client, helperPath: helperPath)
        } catch {
            failure = describe(error)
        }
    }

    private func apply(_ plan: ConnectionPlan) {
        let clientName = name(of: plan.client)
        self.plan = nil
        do {
            let backup = try applyAgentConnection(plan: plan)
            outcome = backup.map {
                String(localized: "Connected. A backup was saved as \(URL(fileURLWithPath: $0).lastPathComponent). Restart \(clientName).")
            } ?? String(localized: "Connected. Restart \(clientName).")
        } catch {
            failure = describe(error)
        }
        Task {
            await refreshStatuses()
        }
    }

    private func copyConfiguration(for client: AgentClient) {
        let snippet = agentConfigurationSnippet(client: client, helperPath: helperPath)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(snippet, forType: .string)
        copiedClient = client
        Task {
            try? await Task.sleep(for: .seconds(2))
            if copiedClient == client {
                copiedClient = nil
            }
        }
    }
}

struct AgentRow: View {
    let status: AgentStatus
    let wasCopied: Bool
    let onConnect: () -> Void
    let onCopy: () -> Void

    private var stateText: String {
        switch status.state {
        case .connected: String(localized: "Connected")
        case .connectedDifferently: String(localized: "Needs an update")
        case .notConnected: String(localized: "Not connected")
        case .clientNotFound: String(localized: "Not installed")
        }
    }

    private var stateColor: Color {
        switch status.state {
        case .connected: .green
        case .connectedDifferently: .orange
        case .notConnected, .clientNotFound: .secondary
        }
    }

    private var connectTitle: String {
        status.state == .connectedDifferently
            ? String(localized: "Update…")
            : String(localized: "Connect…")
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(status.client.brand.imageName)
                .resizable()
                .scaledToFit()
                .frame(width: 20, height: 20)
                .foregroundStyle(.primary.opacity(status.state == .clientNotFound ? 0.35 : 0.8))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: status.name)
                HStack(spacing: 5) {
                    Circle()
                        .fill(stateColor)
                        .frame(width: 6, height: 6)
                    Text(stateText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Button(action: onCopy) {
                Image(systemName: wasCopied ? "checkmark" : "doc.on.doc")
            }
            .help("Copy Configuration")
            .accessibilityLabel("Copy Configuration")
            Button(connectTitle, action: onConnect)
                .disabled(status.state == .connected || status.state == .clientNotFound)
        }
        .controlSize(.small)
        .padding(.vertical, 2)
    }
}

extension ConnectionPlan: @retroactive Identifiable {
    public var id: String {
        configPath + after
    }
}

struct ConnectionReviewSheet: View {
    let plan: ConnectionPlan
    let clientName: String
    let onConfirm: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Review the change")
                .font(.headline)
            Text("Plec adds one entry to the \(clientName) settings. Everything else in the file stays as it is, and a backup copy is saved next to it first.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: plan.configPath)
                .font(.caption.monospaced())
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(plan.diff.enumerated()), id: \.offset) { _, line in
                        DiffLineView(line: line)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 6)
            }
            .frame(height: 280)
            .background(
                Color.primary.opacity(0.04),
                in: RoundedRectangle(cornerRadius: Metrics.cornerMedium, style: .continuous)
            )
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("Apply Change", action: onConfirm)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!plan.changesAnything)
            }
        }
        .padding(20)
        .frame(width: 620)
    }
}

struct DiffLineView: View {
    let line: DiffLine

    private var marker: String {
        switch line.kind {
        case .added: "+"
        case .removed: "-"
        case .unchanged, .skipped: " "
        }
    }

    private var tint: Color {
        switch line.kind {
        case .added: .green
        case .removed: .red
        case .unchanged, .skipped: .clear
        }
    }

    private var isChange: Bool {
        line.kind == .added || line.kind == .removed
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: marker)
                .foregroundStyle(isChange ? tint : Color.clear)
            Text(verbatim: line.kind == .skipped ? "⋯" : line.text)
                .foregroundStyle(isChange ? Color.primary : Color.secondary)
                .textSelection(.enabled)
        }
        .font(.system(size: 11.5, design: .monospaced))
        .padding(.horizontal, 10)
        .padding(.vertical, 1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(isChange ? 0.13 : 0))
    }
}
