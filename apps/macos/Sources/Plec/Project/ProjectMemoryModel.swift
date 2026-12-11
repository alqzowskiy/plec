import Foundation
import Observation
import PlecCore

@Observable
final class ProjectMemoryModel {
    private(set) var status: ProjectStatus?
    private(set) var notes: [String: NoteStaleness] = [:]
    private(set) var markingIDs: Set<String> = []

    @ObservationIgnored var onFailure: ((String) -> Void)?
    @ObservationIgnored private var client: VaultClient?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var isRefreshing = false
    @ObservationIgnored private var wantsAnotherRefresh = false

    var isProjectSpace: Bool {
        status != nil
    }

    func staleness(of id: String) -> NoteStaleness? {
        notes[id]
    }

    func isStale(_ id: String) -> Bool {
        notes[id].map { ProjectMemoryDisplay.showsBadge($0) } ?? false
    }

    func use(_ client: VaultClient?) {
        refreshTask?.cancel()
        self.client = client
        generation += 1
        isRefreshing = false
        wantsAnotherRefresh = false
        status = nil
        notes = [:]
        markingIDs = []
        refresh()
    }

    func refresh() {
        guard client != nil else {
            return
        }
        guard !isRefreshing else {
            wantsAnotherRefresh = true
            return
        }
        isRefreshing = true
        let started = generation
        refreshTask = Task { [weak self] in
            await self?.refreshUntilSettled(started: started)
        }
    }

    private func refreshUntilSettled(started: Int) async {
        repeat {
            wantsAnotherRefresh = false
            await load()
        } while wantsAnotherRefresh && started == generation && !Task.isCancelled
        if started == generation {
            isRefreshing = false
        }
    }

    func load() async {
        guard let client else {
            return
        }
        let started = generation
        let report = try? await client.perform { try $0.projectReport() }
        guard !Task.isCancelled, started == generation else {
            return
        }
        apply(report)
    }

    func apply(_ report: ProjectReport?) {
        status = report?.status
        notes = Dictionary(
            (report?.notes ?? []).map { ($0.id, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
    }

    @discardableResult
    func markVerified(_ id: String) async -> Bool {
        guard let client, !markingIDs.contains(id) else {
            return false
        }
        markingIDs.insert(id)
        defer {
            markingIDs.remove(id)
        }
        do {
            _ = try await client.perform { try $0.markVerified(id: id) }
            await load()
            return true
        } catch {
            onFailure?(describe(error))
            return false
        }
    }

    func setRoot(_ path: String?) async {
        guard let client else {
            return
        }
        do {
            _ = try await client.perform { try $0.setProjectRoot(path: path) }
            await load()
        } catch {
            onFailure?(describe(error))
        }
    }

    func chooseRoot() async {
        guard let folder = SpaceFolderPicker.chooseFolder() else {
            return
        }
        await setRoot(folder)
    }
}
