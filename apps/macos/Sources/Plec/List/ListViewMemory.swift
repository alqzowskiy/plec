import Foundation
import Observation
import PlecCore

nonisolated enum ListViewMode: String, CaseIterable, Identifiable, Sendable {
    case list
    case table
    case kanban

    var id: String {
        rawValue
    }

    var title: String {
        switch self {
        case .list: String(localized: "List")
        case .table: String(localized: "Table")
        case .kanban: String(localized: "Kanban")
        }
    }

    var symbolName: String {
        switch self {
        case .list: "list.bullet"
        case .table: "tablecells"
        case .kanban: "rectangle.split.3x1"
        }
    }
}

nonisolated struct TableSort: Equatable, Sendable {
    var column: String
    var ascending: Bool

    static let byTitle = TableSort(column: TableColumnSpec.titleID, ascending: true)

    func choosing(_ column: String) -> TableSort {
        column == self.column ? TableSort(column: column, ascending: !ascending) : TableSort(column: column, ascending: true)
    }
}

nonisolated struct ListViewSettings: Equatable, Sendable {
    var mode: ListViewMode?
    var hiddenColumns: Set<String> = []
    var sort: TableSort?
    var groupBy: String?

    init(mode: ListViewMode? = nil, hiddenColumns: Set<String> = [], sort: TableSort? = nil, groupBy: String? = nil) {
        self.mode = mode
        self.hiddenColumns = hiddenColumns
        self.sort = sort
        self.groupBy = groupBy
    }

    init(storedValue: [String: Any]) {
        mode = (storedValue["view"] as? String).flatMap(ListViewMode.init(rawValue:))
        hiddenColumns = Set(storedValue["hidden"] as? [String] ?? [])
        if let column = storedValue["sort"] as? String {
            sort = TableSort(column: column, ascending: storedValue["ascending"] as? Bool ?? true)
        }
        groupBy = storedValue["group"] as? String
    }

    var storedValue: [String: Any] {
        var value: [String: Any] = [:]
        if let mode {
            value["view"] = mode.rawValue
        }
        if !hiddenColumns.isEmpty {
            value["hidden"] = hiddenColumns.sorted()
        }
        if let sort {
            value["sort"] = sort.column
            value["ascending"] = sort.ascending
        }
        if let groupBy {
            value["group"] = groupBy
        }
        return value
    }
}

@Observable
final class ListViewMemory {
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private var volatile: [String: [String: Any]] = [:]
    private var changes = 0

    init(defaults: UserDefaults?) {
        self.defaults = defaults
    }

    static func live() -> ListViewMemory {
        ListViewMemory(defaults: AppEnvironment.isRunningTests ? nil : .standard)
    }

    func settings(inSpace path: String, type: ObjectType) -> ListViewSettings {
        _ = changes
        let key = Self.key(path, type)
        let stored = defaults == nil ? volatile[key] : defaults?.dictionary(forKey: key)
        return stored.map(ListViewSettings.init(storedValue:)) ?? ListViewSettings()
    }

    func update(inSpace path: String, type: ObjectType, _ change: (inout ListViewSettings) -> Void) {
        var settings = settings(inSpace: path, type: type)
        let before = settings
        change(&settings)
        guard settings != before else {
            return
        }
        let key = Self.key(path, type)
        if let defaults {
            defaults.set(settings.storedValue, forKey: key)
        } else {
            volatile[key] = settings.storedValue
        }
        changes += 1
    }

    private static func key(_ path: String, _ type: ObjectType) -> String {
        "listView.\(path).\(type.storageName)"
    }
}
