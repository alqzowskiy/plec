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
