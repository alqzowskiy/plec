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
        history.visit(current)
    }

    func startHistory(at start: NavigationLocation) {
        hasPendingLocation = false
        show(start)
        history.reset(to: start)
    }

    func forgetLocations(ofObject objectID: String) {
        history.forget { $0.objectID == objectID }
    }

    func forgetLocations(ofBoard path: String) {
        history.forget { $0.selection == .board(path) }
    }

    private func forgetUnavailableLocations() {
        let boardPaths = Set(boards.map(\.path))
        let tagNames = Set(tags.map(\.tag))
        history.forget { location in
            switch location.selection {
            case .board(let path): !boardPaths.contains(path)
            case .tag(let tag): !tagNames.contains(tag)
            case .home, .objects, .activity, .trash: false
            }
        }
    }

    private func show(_ target: NavigationLocation) {
        isShowingRecordedLocation = true
        selection = target.selection
        selectedObjectID = target.objectID
        isShowingRecordedLocation = false
    }
}
