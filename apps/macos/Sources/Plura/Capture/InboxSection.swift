import PluraCore
import SwiftUI

@MainActor
final class InboxLoader {
    private var key: AnyHashable?
    private var task: Task<Void, Never>?

    func request(_ newKey: AnyHashable, work: @escaping () async -> Void) {
        guard newKey != key else {
            return
        }
        key = newKey
        task?.cancel()
        task = Task {
            await work()
        }
    }

    deinit {
        task?.cancel()
    }
}

struct InboxSection: View {
    @Environment(AppModel.self) private var model
    @State private var items: [ObjectSummary] = []
    @State private var total = 0
    @State private var loader = InboxLoader()

    static let visibleLimit = 5

    private struct ReloadKey: Hashable {
        let vault: String
        let objects: Int
    }

    var body: some View {
        loader.request(ReloadKey(vault: model.vaultPath, objects: model.objectsVersion)) {
            await load()
        }
        return Group {
            if !items.isEmpty {
                InboxCard(
                    items: Array(items.prefix(Self.visibleLimit)),
                    total: total,
                    onOpen: { id in
                        Task {
                            await model.open(objectID: id)
                        }
                    },
                    onDone: markDone,
                    onShowAll: {
                        model.selection = .tag(CaptureIntent.inboxTag)
                        model.selectedObjectID = nil
                    }
                )
            }
        }
    }

    private func load() async {
        guard let client = model.client else {
            items = []
            total = 0
            return
        }
        let page = try? await client.perform { try CaptureWriter.inbox(in: $0) }
        guard let page, !Task.isCancelled else {
            return
        }
        items = page.items
        total = Int(page.total)
    }

    private func markDone(_ item: ObjectSummary) {
        guard let client = model.client else {
            return
        }
        items.removeAll { $0.id == item.id }
        total = max(total - 1, items.count)
        let id = item.id
        Task {
            do {
                try await client.perform { try CaptureWriter.removeInboxTag(from: id, in: $0) }
            } catch {
                model.alertMessage = describe(error)
            }
            await load()
        }
    }
}

struct InboxCard: View {
    static let accessibilityID = "capture.inbox"

    let items: [ObjectSummary]
    let total: Int
    let onOpen: (String) -> Void
    let onDone: (ObjectSummary) -> Void
    let onShowAll: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(CaptureStrings.Inbox.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                    .tracking(0.4)
                Text(verbatim: String(total))
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
                Spacer(minLength: 0)
                if total > items.count {
                    Button(CaptureStrings.Inbox.showAll(total), action: onShowAll)
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            VStack(spacing: 0) {
                ForEach(items, id: \.id) { item in
                    InboxRow(item: item, onOpen: { onOpen(item.id) }, onDone: { onDone(item) })
                }
            }
            .padding(6)
            .background(
                Color.primary.opacity(0.03),
                in: RoundedRectangle(cornerRadius: Metrics.cornerLarge, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Metrics.cornerLarge, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
            )
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(InboxCard.accessibilityID)
    }
}

private struct InboxRow: View {
    let item: ObjectSummary
    let onOpen: () -> Void
    let onDone: () -> Void
    @State private var isHovered = false

    private var relativeTime: String? {
        guard let date = try? Date(item.updated, strategy: .iso8601) else {
            return nil
        }
        return date.formatted(.relative(presentation: .named))
    }

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onOpen) {
                HStack(spacing: 9) {
                    TypeGlyph(type: item.objectType, size: 20)
                    Text(verbatim: item.title)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if let relativeTime {
                Text(verbatim: relativeTime)
                    .font(.callout)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            Button(CaptureStrings.Inbox.done, action: onDone)
                .buttonStyle(.borderless)
                .controlSize(.small)
                .foregroundStyle(.secondary)
                .help(CaptureStrings.Inbox.doneHelp)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            Color.primary.opacity(isHovered ? 0.05 : 0),
            in: RoundedRectangle(cornerRadius: Metrics.cornerSmall, style: .continuous)
        )
        .onHover { hovering in
            isHovered = hovering
        }
    }
}
