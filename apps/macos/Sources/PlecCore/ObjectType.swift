public struct ObjectType: Hashable, Sendable, CustomStringConvertible {
    public let id: String

    public init(id: String) {
        self.id = id
    }

    public var description: String {
        id
    }

    public static let paper = ObjectType(id: "paper")
    public static let concept = ObjectType(id: "concept")
    public static let idea = ObjectType(id: "idea")
    public static let direction = ObjectType(id: "direction")
}
