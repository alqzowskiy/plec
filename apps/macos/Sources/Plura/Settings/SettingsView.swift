import PluraCore
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") {
                GeneralSettingsView()
            }
            Tab("Spaces", systemImage: "square.stack.3d.up") {
                VaultSettingsView()
            }
            Tab("Agents", systemImage: "cable.connector") {
                ClaudeSettingsView()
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
                Text("Checking asks GitHub once a day whether a newer release exists. Nothing about you or your vault is sent. This is the only network use besides arXiv.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Section {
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
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Use This Folder")
        panel.directoryURL = URL(fileURLWithPath: model.vaultPath)
        guard panel.runModal() == .OK, let folder = panel.url else {
            return
        }
        rebuildSummary = nil
        Task {
            await model.addExistingSpace(at: folder.path(percentEncoded: false))
        }
    }

    private func rebuildIndex() {
        guard let client = model.client else {
            return
        }
        isRebuilding = true
        Task {
            do {
                let counts = try await client.perform { try $0.rebuildIndex() }
                let objects = counts.papers + counts.concepts + counts.ideas + counts.directions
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

struct ClaudeSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var status: ConnectionStatus?
    @State private var plan: ConnectionPlan?
    @State private var outcome: String?
    @State private var failure: String?
    @State private var didCopy = false

    private var helperPath: String {
        AppEnvironment.bundledServerPath
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Claude Desktop") {
                    statusLabel
                }
                LabeledContent("Connection") {
                    HStack {
                        Button(connectTitle, action: reviewConnection)
                            .disabled(status?.state == .connected || status?.state == .claudeNotFound)
                        Button(didCopy ? String(localized: "Copied") : String(localized: "Copy Configuration"), action: copyConfiguration)
                    }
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
                Text("Plura has no built-in AI. Connecting lets Claude read and edit this vault through the bundled MCP server. Restart Claude Desktop after connecting. For Codex, Gemini, Cursor and any other agent that speaks MCP, press Copy Configuration and paste the entry into its settings.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .task(id: model.vaultPath) {
            await refreshStatus()
        }
        .sheet(item: $plan) { plan in
            ConnectionReviewSheet(plan: plan) {
                apply(plan)
            }
        }
    }

    private var connectTitle: String {
        status?.state == .connectedDifferently
            ? String(localized: "Update Connection…")
            : String(localized: "Connect to Claude Desktop…")
    }

    @ViewBuilder
    private var statusLabel: some View {
        switch status?.state {
        case .connected:
            Label("Connected to this vault", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .connectedDifferently:
            Label("Connected with other settings", systemImage: "exclamationmark.circle.fill")
                .foregroundStyle(.orange)
        case .notConnected:
            Label("Found, not connected", systemImage: "circle.dashed")
                .foregroundStyle(.secondary)
        case .claudeNotFound:
            Label("Not installed", systemImage: "xmark.circle")
                .foregroundStyle(.secondary)
        case .none:
            ProgressView()
                .controlSize(.small)
        }
    }

    private func refreshStatus() async {
        let helperPath = helperPath
        let vaultPath = model.vaultPath
        status = try? await Task.detached {
            try claudeConnectionStatus(helperPath: helperPath, vaultPath: vaultPath)
        }.value
    }

    private func reviewConnection() {
        outcome = nil
        failure = nil
        do {
            plan = try planClaudeConnection(helperPath: helperPath, vaultPath: model.vaultPath)
        } catch {
            failure = describe(error)
        }
    }

    private func apply(_ plan: ConnectionPlan) {
        self.plan = nil
        do {
            let backup = try applyClaudeConnection(plan: plan)
            outcome = backup.map {
                String(localized: "Connected. A backup was saved as \(URL(fileURLWithPath: $0).lastPathComponent). Restart Claude Desktop.")
            } ?? String(localized: "Connected. Restart Claude Desktop.")
        } catch {
            failure = describe(error)
        }
        Task {
            await refreshStatus()
        }
    }

    private func copyConfiguration() {
        let snippet = claudeConfigurationSnippet(helperPath: helperPath, vaultPath: model.vaultPath)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(snippet, forType: .string)
        didCopy = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            didCopy = false
        }
    }
}

extension ConnectionPlan: @retroactive Identifiable {
    public var id: String {
        after
    }
}

struct ConnectionReviewSheet: View {
    let plan: ConnectionPlan
    let onConfirm: () -> Void
    @Environment(\.dismiss) private var dismiss

    private var changedLines: [DiffLine] {
        plan.diff
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Review the change")
                .font(.headline)
            Text("Plura adds one entry to the Claude Desktop configuration. Everything else in the file stays as it is, and a backup copy is saved next to it first.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(plan.configPath)
                .font(.caption.monospaced())
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(changedLines.enumerated()), id: \.offset) { _, line in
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
        case .unchanged: " "
        }
    }

    private var tint: Color {
        switch line.kind {
        case .added: .green
        case .removed: .red
        case .unchanged: .clear
        }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: marker)
                .foregroundStyle(line.kind == .unchanged ? Color.clear : tint)
            Text(verbatim: line.text)
                .foregroundStyle(line.kind == .unchanged ? Color.secondary : Color.primary)
                .textSelection(.enabled)
        }
        .font(.system(size: 11.5, design: .monospaced))
        .padding(.horizontal, 10)
        .padding(.vertical, 1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(line.kind == .unchanged ? 0 : 0.13))
    }
}
