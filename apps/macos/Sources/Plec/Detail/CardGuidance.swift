import PlecCore

extension ObjectType {
    static let creationOrder: [ObjectType] = [.concept, .idea, .direction, .paper]

    var namePrompt: String {
        switch self {
        case .paper: String(localized: "Name this paper")
        case .concept: String(localized: "Name this concept")
        case .idea: String(localized: "Name this idea")
        case .direction: String(localized: "Name this direction")
        }
    }

    var bodyGuidance: String? {
        switch self {
        case .paper:
            nil
        case .concept:
            String(localized: "Define it in a sentence or two.\nGive an example of where it shows up.\nType [[ to link the papers and ideas it comes from.")
        case .idea:
            String(localized: "State the claim in one sentence.\nWhy might it be true? Link the papers and concepts behind it with [[.\nHow would you test it?")
        case .direction:
            String(localized: "What does this direction cover, and what does it leave out?\nWhich questions are still open?")
        }
    }
}
