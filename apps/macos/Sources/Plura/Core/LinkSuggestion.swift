import PluraCore

nonisolated struct LinkSuggestion: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let linkTarget: String
    let objectType: ObjectType
}
