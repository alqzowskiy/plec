import Foundation
import PlecCore

extension SidebarSelection {
    var showsObjectDetail: Bool {
        switch self {
        case .objects, .tag: true
        case .home, .board, .activity, .trash: false
        }
    }
}

struct NavigationLocation: Hashable {
    let selection: SidebarSelection
    let objectID: String?

    init(selection: SidebarSelection, objectID: String? = nil) {
        self.selection = selection
        self.objectID = selection.showsObjectDetail ? objectID : nil
    }

    static let home = NavigationLocation(selection: .home)
}

struct NavigationHistory: Equatable {
    static let limit = 100

    private(set) var back: [NavigationLocation] = []
    private(set) var current: NavigationLocation?
    private(set) var forward: [NavigationLocation] = []

    var canGoBack: Bool {
        !back.isEmpty
    }

    var canGoForward: Bool {
        !forward.isEmpty
    }

    mutating func reset(to location: NavigationLocation?) {
        back = []
        forward = []
        current = location
    }

    @discardableResult
    mutating func visit(_ location: NavigationLocation) -> Bool {
        guard location != current else {
            return false
        }
        if let current {
            back.append(current)
            if back.count > Self.limit {
                back.removeFirst(back.count - Self.limit)
            }
        } else if back.last == location {
            back.removeLast()
        }
        current = location
        forward = []
        return true
    }

    mutating func goBack() -> NavigationLocation? {
        guard let previous = back.popLast() else {
            return nil
        }
        if let current {
            forward.append(current)
        }
        current = previous
        return previous
    }

    mutating func goForward() -> NavigationLocation? {
        guard let next = forward.popLast() else {
            return nil
        }
        if let current {
            back.append(current)
        }
        current = next
        return next
    }

    mutating func forget(where isGone: (NavigationLocation) -> Bool) {
        if let current, isGone(current) {
            self.current = nil
        }
        back = Self.merged(back.filter { !isGone($0) }, next: current)
        forward = Self.merged(forward.filter { !isGone($0) }, next: current)
    }

    private static func merged(
        _ locations: [NavigationLocation],
        next neighbour: NavigationLocation?
    ) -> [NavigationLocation] {
        var result: [NavigationLocation] = []
        for location in locations where location != result.last {
            result.append(location)
        }
        if let last = result.last, last == neighbour {
            result.removeLast()
        }
        return result
    }
}
