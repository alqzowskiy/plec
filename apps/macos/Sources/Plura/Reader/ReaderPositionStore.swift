import Foundation

struct ReaderPositionStore {
    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    static func key(for objectID: String) -> String {
        "reader.lastPage.\(objectID)"
    }

    func lastPage(for objectID: String, pageCount: Int) -> Int {
        guard pageCount > 0, let stored = defaults.object(forKey: Self.key(for: objectID)) as? Int else {
            return 0
        }
        return min(max(stored, 0), pageCount - 1)
    }

    func remember(_ pageIndex: Int, for objectID: String) {
        defaults.set(max(pageIndex, 0), forKey: Self.key(for: objectID))
    }
}
