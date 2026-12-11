import PlecCore

extension DisplayText {
    static func fieldHelp(_ name: String) -> String? {
        switch name {
        case "directions":
            String(localized: "The research areas this card is filed under. Each direction lists the cards filed under it.")
        case "tags":
            String(localized: "Loose labels for finding cards later. To say how two cards relate, link one to the other instead.")
        default:
            nil
        }
    }
}

extension ObjectType {
    static let creationOrder: [ObjectType] = [.concept, .idea, .direction, .paper]

    var namePrompt: String {
        switch self {
        case .paper: String(localized: "Name this paper")
        case .concept: String(localized: "Name this concept")
        case .idea: String(localized: "Name this idea")
        case .direction: String(localized: "Name this direction")
        default: String(localized: "Title")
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
        default:
            nil
        }
    }
}
