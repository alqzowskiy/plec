import PlecCore
import SwiftUI

nonisolated struct ActivitySession: Identifiable, Equatable, Sendable {
    let id: String
    let actor: String
    let entries: [ActivityEntry]

    var startedAt: Date? {
        entries.last.flatMap { ActivityClock.date(from: $0.time) }
    }

    var pendingCount: Int {
        entries.count { !$0.undone }
    }

    static func grouped(_ entries: [ActivityEntry]) -> [ActivitySession] {
        var order: [String] = []
        var bySession: [String: [ActivityEntry]] = [:]
        for entry in entries {
            if bySession[entry.session] == nil {
                order.append(entry.session)
            }
            bySession[entry.session, default: []].append(entry)
        }
        return order.map { session in
            let grouped = bySession[session] ?? []
            return ActivitySession(id: session, actor: grouped.first?.actor ?? "", entries: grouped)
        }
    }
}

nonisolated enum ActivityClock {
    static func date(from timestamp: String) -> Date? {
        try? Date(timestamp, strategy: .iso8601)
    }

    static func relative(_ timestamp: String, now: Date = .now) -> String {
        guard let date = date(from: timestamp) else {
            return ""
        }
        return date.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))
    }
}

extension ActivityAction {
    var title: String {
        switch self {
        case .created: String(localized: "Created")
        case .imported: String(localized: "Imported")
        case .updated: String(localized: "Changed")
        case .linked: String(localized: "Linked")
        case .unlinked: String(localized: "Unlinked")
        case .trashed: String(localized: "Moved to Trash")
        case .restored: String(localized: "Restored")
        case .boardCreated: String(localized: "Created board")
        case .boardChanged: String(localized: "Changed board")
        case .boardRenamed: String(localized: "Renamed board")
        case .boardTrashed: String(localized: "Moved board to Trash")
        }
    }

    var symbolName: String {
        switch self {
        case .created, .boardCreated: "plus.circle"
        case .imported: "square.and.arrow.down"
        case .updated, .boardChanged, .boardRenamed: "pencil.circle"
        case .linked: "link.circle"
        case .unlinked: "link.badge.plus"
        case .trashed, .boardTrashed: "trash.circle"
        case .restored: "arrow.uturn.backward.circle"
        }
    }
}

struct ActivityScreen: View {
    @Environment(AppModel.self) private var model
    @State private var sessions: [ActivitySession] = []
    @State private var hasLoaded = false
    @State private var notice: String?

    private static let entryLimit: UInt32 = 300

    private struct ReloadKey: Hashable {
        let objects: Int
        let boards: Int
        let trash: Int
        let journal: Int
        let vault: String
    }

    var body: some View {
        Group {
            if hasLoaded, sessions.isEmpty {
                EmptyStateView(
                    symbol: "clock.arrow.circlepath",
                    title: String(localized: "No agent activity yet"),
                    message: String(
                        localized:
                            "When an agent connected through MCP creates or changes something in this space, it is listed here and can be undone."
                    )
                )
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        header
                        ForEach(sessions) { session in
                            ActivitySessionView(
                                session: session,
                                onUndo: { entry in
                                    Task {
                                        await undo(entry)
                                    }
                                },
                                onUndoAll: {
                                    Task {
                                        await undoAll(session)
                                    }
                                },
                                onOpen: open
                            )
                        }
                    }
                    .padding(.horizontal, Metrics.pagePadding)
                    .padding(.vertical, 32)
                    .frame(maxWidth: Metrics.pageWidth, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .navigationTitle("Agent Activity")
        .task(
            id: ReloadKey(
                objects: model.objectsVersion,
                boards: model.boardsVersion,
                trash: model.trashVersion,
                journal: model.agentActivity.journalVersion,
                vault: model.vaultPath
            )
        ) {
            await load()
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Agent Activity")
                .font(.system(size: 28, weight: .bold))
            Text("Everything agents changed in this space, newest first. Undo puts the files back exactly as they were.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let notice {
                Label(notice, systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
            }
        }
    }

    private func load() async {
        guard let client = model.client else {
            return
        }
        let limit = Self.entryLimit
        let entries = (try? await client.perform { try $0.listActivity(limit: limit) }) ?? []
        guard !Task.isCancelled else {
            return
        }
        sessions = ActivitySession.grouped(entries)
        hasLoaded = true
    }

    private func undo(_ entry: ActivityEntry) async {
        guard let client = model.client else {
            return
        }
        notice = nil
        do {
            _ = try await client.perform { try $0.undoActivity(id: entry.id) }
        } catch {
            model.alertMessage = describe(error)
        }
        await load()
    }

    private func undoAll(_ session: ActivitySession) async {
        guard let client = model.client else {
            return
        }
        notice = nil
        do {
            let summary = try await client.perform { try $0.undoActivitySession(session: session.id) }
            if summary.skipped > 0 {
                notice = String(
                    localized:
                        "Undone: \(Int(summary.undone)). Left as they are: \(Int(summary.skipped)), because the files changed afterwards."
                )
            }
        } catch {
            model.alertMessage = describe(error)
        }
        await load()
    }

    private func open(_ entry: ActivityEntry) {
        if let objectID = entry.objectId, entry.objectType != nil {
            Task {
                await model.open(objectID: objectID)
            }
        } else if entry.objectType == nil, model.boards.contains(where: { $0.path == entry.path }) {
            model.selection = .board(entry.path)
        }
    }
}

struct ActivitySessionView: View {
    let session: ActivitySession
    let onUndo: (ActivityEntry) -> Void
    let onUndoAll: () -> Void
    let onOpen: (ActivityEntry) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: session.actor)
                    .font(.headline)
                if let startedAt = session.startedAt {
                    Text(startedAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Text("Changes: \(session.entries.count)")
                    .font(.callout)
                    .foregroundStyle(.tertiary)
                Spacer(minLength: 0)
                if session.pendingCount > 1 {
                    Button("Undo All", action: onUndoAll)
                        .controlSize(.small)
                }
            }
            .padding(.bottom, 6)
            VStack(spacing: 0) {
                ForEach(Array(session.entries.enumerated()), id: \.element.id) { index, entry in
                    if index > 0 {
                        Divider()
                            .padding(.leading, 40)
                    }
                    ActivityRow(entry: entry, onUndo: { onUndo(entry) }, onOpen: { onOpen(entry) })
                }
            }
            .padding(.horizontal, 12)
            .background(
                Color.primary.opacity(0.04),
                in: RoundedRectangle(cornerRadius: Metrics.cornerLarge, style: .continuous)
            )
        }
    }
}

struct ActivityRow: View {
    let entry: ActivityEntry
    let onUndo: () -> Void
    let onOpen: () -> Void
    @Environment(\.typeCatalog) private var catalog

    private var tint: Color {
        entry.objectType.map { catalog.tint(of: $0) } ?? .secondary
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: entry.action.symbolName)
                .font(.title3)
                .foregroundStyle(entry.undone ? AnyShapeStyle(.tertiary) : AnyShapeStyle(tint))
                .frame(width: 28)
            Button(action: onOpen) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: entry.subject)
                        .lineLimit(1)
                        .strikethrough(entry.undone, color: .secondary)
                        .foregroundStyle(entry.undone ? .secondary : .primary)
                    HStack(spacing: 5) {
                        Text(verbatim: entry.action.title)
                        if let type = entry.objectType {
                            Text(verbatim: "·")
                            Text(verbatim: catalog.singularTitle(of: type))
                        }
                        Text(verbatim: "·")
                        Text(verbatim: ActivityClock.relative(entry.time))
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if entry.undone {
                Text("Undone")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            } else {
                Button("Undo", action: onUndo)
                    .controlSize(.small)
                    .accessibilityLabel(Text("Undo: \(entry.subject)"))
            }
        }
        .padding(.vertical, 9)
    }
}
