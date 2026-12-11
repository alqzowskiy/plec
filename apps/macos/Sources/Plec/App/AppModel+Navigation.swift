import Foundation
import PlecCore

extension AppModel {
    var location: NavigationLocation {
        NavigationLocation(selection: selection ?? .home, objectID: selectedObjectID)
    }

    var canGoBack: Bool {
        history.canGoBack || hasLeftCurrentEntry
    }

    var canGoForward: Bool {
        history.canGoForward && !hasLeftCurrentEntry
    }

    private var hasLeftCurrentEntry: Bool {
        guard let current = history.current else {
            return false
        }
        return current != location
    }

    func goBack() {
        commitPendingLocation()
        forgetUnavailableLocations()
        if let target = history.goBack() {
            show(target)
        }
    }

    func goForward() {
        commitPendingLocation()
        forgetUnavailableLocations()
        if let target = history.goForward() {
            show(target)
        }
    }

    func reveal(objectID: String, of type: ObjectType) {
        if selection?.showsObjectDetail != true {
            selection = .objects(type)
        }
        selectedObjectID = objectID
    }

    func locationMayHaveChanged() {
        guard !isShowingRecordedLocation, !hasPendingLocation else {
            return
        }
        hasPendingLocation = true
        Task { [weak self] in
            self?.commitPendingLocation()
        }
    }

    func commitPendingLocation() {
        guard hasPendingLocation else {
            return
        }
        hasPendingLocation = false
        guard phase == .ready, client != nil else {
            return
        }
        let current = location
        if history.visit(current) {
            didVisit(current)
        }
    }

    func restoreLastLocation() async {
        var start = NavigationLocation.home
        if let saved = navigationMemory.lastLocation(inSpace: vaultPath, knownTypes: typeCatalog.allTypes),
            await isAvailable(saved)
        {
            start = saved
        }
        startHistory(at: start)
    }

    private func isAvailable(_ location: NavigationLocation) async -> Bool {
        switch location.selection {
        case .board(let path):
            guard boards.contains(where: { $0.path == path }) else {
                return false
            }
        case .tag(let tag):
            guard tags.contains(where: { $0.tag == tag }) else {
                return false
            }
        case .objects(let type):
            guard typeCatalog.contains(type) else {
                return false
            }
        case .home, .activity, .trash:
            break
        }
        guard let objectID = location.objectID else {
            return true
        }
        guard let client else {
            return false
        }
        return (try? await client.perform { try $0.getObject(id: objectID) }) != nil
    }

    func startHistory(at start: NavigationLocation) {
        hasPendingLocation = false
        recentItems = navigationMemory.recentItems(inSpace: vaultPath)
        show(start)
        history.reset(to: start)
    }

    func forgetLocations(ofObject objectID: String) {
        history.forget { $0.objectID == objectID }
        forgetRecent(.object(objectID))
    }

    func forgetLocations(ofBoard path: String) {
        history.forget { $0.selection == .board(path) }
        forgetRecent(.board(path))
    }

    func recentResults(limit: Int) async -> [QuickOpenResult] {
        guard let client else {
            return []
        }
        let items = recentItems
        let objectIDs = items.compactMap { item -> String? in
            guard case .object(let id) = item else {
                return nil
            }
            return id
        }
        let details = (try? await client.perform { workspace in
            objectIDs.compactMap { try? workspace.getObject(id: $0) }
        }) ?? []
        let objects = Dictionary(details.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let boardNames = Dictionary(boards.map { ($0.path, $0.name) }, uniquingKeysWith: { first, _ in first })
        let resolved = items.compactMap { item -> QuickOpenResult? in
            switch item {
            case .object(let id):
                objects[id].map { .object(id: $0.id, type: $0.objectType, title: $0.title, detail: "") }
            case .board(let path):
                boardNames[path].map { .board(path: path, name: $0) }
            }
        }
        return Array(resolved.prefix(limit))
    }

    private func forgetUnavailableLocations() {
        let boardPaths = Set(boards.map(\.path))
        let tagNames = Set(tags.map(\.tag))
        let catalog = typeCatalog
        history.forget { location in
            switch location.selection {
            case .board(let path): !boardPaths.contains(path)
            case .tag(let tag): !tagNames.contains(tag)
            case .objects(let type): !catalog.contains(type)
            case .home, .activity, .trash: false
            }
        }
    }

    private func show(_ target: NavigationLocation) {
        isShowingRecordedLocation = true
        selection = target.selection
        selectedObjectID = target.objectID
        isShowingRecordedLocation = false
        didVisit(target)
    }

    private func didVisit(_ location: NavigationLocation) {
        navigationMemory.remember(location, inSpace: vaultPath)
        guard let item = RecentItem(location) else {
            return
        }
        recentItems = RecentItem.adding(item, to: recentItems)
        navigationMemory.remember(recentItems, inSpace: vaultPath)
    }

    private func forgetRecent(_ item: RecentItem) {
        guard recentItems.contains(item) else {
            return
        }
        recentItems.removeAll { $0 == item }
        navigationMemory.remember(recentItems, inSpace: vaultPath)
    }
}
