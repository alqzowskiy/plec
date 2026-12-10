import PlecCore

extension ObjectType {
    var namePrompt: String {
        switch self {
        case .paper: String(localized: "Name this paper")
        case .concept: String(localized: "Name this concept")
        case .idea: String(localized: "Name this idea")
        case .direction: String(localized: "Name this direction")
        }
    }
}
