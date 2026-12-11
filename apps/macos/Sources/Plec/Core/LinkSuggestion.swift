import PlecCore

nonisolated struct LinkSuggestion: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let linkTarget: String
    let objectType: ObjectType
    var appearance: TypeAppearance?

    var shownAppearance: TypeAppearance {
        appearance ?? .unknown(objectType)
    }
}
