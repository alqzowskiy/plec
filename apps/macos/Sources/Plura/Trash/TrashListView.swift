import PluraCore
import SwiftUI

struct TrashListView: View {
    @Environment(AppModel.self) private var model
    @State private var entries: [TrashEntry] = []
    @State private var hasLoaded = false
    @State private var entryPendingDeletion: TrashEntry?
    @State private var isConfirmingEmptying = false

    var body: some View {
        Group {
            if hasLoaded, entries.isEmpty {
                EmptyStateView(
                    symbol: "trash",
                    title: String(localized: "Trash is empty"),
                    message: String(localized: "Objects and boards you delete land here and can be restored.")
                )
            } else {
                List {
                    ForEach(entries, id: \.trashPath) { entry in
                        row(for: entry)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack(spacing: 8) {
                Text("Trash")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Palette.textPrimary)
                Spacer(minLength: 0)
                Button("Empty Trash…") {
                    isConfirmingEmptying = true
                }
                .controlSize(.small)
                .disabled(entries.isEmpty)
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .padding(.bottom, 8)
        }
        .task(id: model.trashVersion) {
            await reload()
        }
        .confirmationDialog(
            "Delete “\(entryPendingDeletion?.title ?? "")” for good?",
            isPresented: Binding(
                get: { entryPendingDeletion != nil },
                set: { isPresented in
                    if !isPresented {
                        entryPendingDeletion = nil
                    }
                }
            )
        ) {
            Button("Delete Permanently", role: .destructive) {
                if let entry = entryPendingDeletion {
                    perform { try $0.deleteTrashEntry(trashPath: entry.trashPath) }
                }
            }
        } message: {
            Text("The file is removed from the vault and cannot be restored.")
        }
        .confirmationDialog("Empty the trash?", isPresented: $isConfirmingEmptying) {
            Button("Delete Everything Permanently", role: .destructive) {
                perform { _ = try $0.emptyTrash() }
            }
        } message: {
            Text("Items to delete: \(entries.count). They are removed from the vault and cannot be restored.")
        }
    }

    private func row(for entry: TrashEntry) -> some View {
        HStack(spacing: 10) {
            if let type = entry.objectType {
                TypeGlyph(type: type)
            } else {
                Image(systemName: "rectangle.3.group")
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.title)
                    .lineLimit(1)
                Text(entry.trashPath)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Button("Restore") {
                perform { _ = try $0.restoreTrashEntry(trashPath: entry.trashPath) }
            }
            Button {
                entryPendingDeletion = entry
            } label: {
                Image(systemName: "trash")
            }
            .help("Delete Permanently")
            .accessibilityLabel("Delete Permanently")
        }
        .controlSize(.small)
        .padding(.vertical, 3)
    }

    private func reload() async {
        guard let client = model.client else {
            return
        }
        entries = (try? await client.perform { try $0.listTrash() }) ?? []
        hasLoaded = true
    }

    private func perform(_ work: @Sendable @escaping (Workspace) throws -> Void) {
        guard let client = model.client else {
            return
        }
        Task {
            do {
                try await client.perform(work)
            } catch {
                model.alertMessage = describe(error)
            }
            await reload()
            await model.refreshSidebar()
        }
    }
}
