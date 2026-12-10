import Foundation

enum RecentItem: Hashable {
    case object(String)
    case board(String)

    static let limit = 12

    init?(_ location: NavigationLocation) {
        if let objectID = location.objectID {
            self = .object(objectID)
        } else if case .board(let path) = location.selection {
            self = .board(path)
        } else {
            return nil
        }
    }

    init?(storedValue: String) {
        if storedValue.hasPrefix("object:") {
            self = .object(String(storedValue.dropFirst("object:".count)))
        } else if storedValue.hasPrefix("board:") {
            self = .board(String(storedValue.dropFirst("board:".count)))
        } else {
            return nil
        }
    }

    var storedValue: String {
        switch self {
        case .object(let id): "object:\(id)"
        case .board(let path): "board:\(path)"
        }
    }

    static func adding(_ item: RecentItem, to items: [RecentItem]) -> [RecentItem] {
        Array(([item] + items.filter { $0 != item }).prefix(limit))
    }
}

final class NavigationMemory {
    private let defaults: UserDefaults?
    private var volatile: [String: Any] = [:]

    init(defaults: UserDefaults?) {
        self.defaults = defaults
    }

    static func live() -> NavigationMemory {
        NavigationMemory(defaults: AppEnvironment.isRunningTests ? nil : .standard)
    }

    func recentItems(inSpace path: String) -> [RecentItem] {
        let stored = value(forKey: Self.recentKey(path)) as? [String] ?? []
        return stored.compactMap(RecentItem.init(storedValue:))
    }

    func remember(_ items: [RecentItem], inSpace path: String) {
        set(items.map(\.storedValue), forKey: Self.recentKey(path))
    }

    private func value(forKey key: String) -> Any? {
        guard let defaults else {
            return volatile[key]
        }
        return defaults.object(forKey: key)
    }

    private func set(_ value: Any, forKey key: String) {
        guard let defaults else {
            volatile[key] = value
            return
        }
        defaults.set(value, forKey: key)
    }

    private static func recentKey(_ path: String) -> String {
        "navigation.recent.\(path)"
    }
}
