import Foundation

nonisolated enum TokenSuggestion: Hashable, Sendable {
    case existing(String)
    case create(String)
    case add(String)

    var value: String {
        switch self {
        case .existing(let value), .create(let value), .add(let value): value
        }
    }
}

nonisolated enum TokenSuggestions {
    static let limit = 6

    static func entries(
        typed: String,
        candidates: [String],
        chosen: [String],
        createsMissing: Bool
    ) -> [TokenSuggestion] {
        let query = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        let available = candidates.filter { candidate in
            !chosen.contains { same($0, candidate) }
        }
        guard !query.isEmpty else {
            return available.prefix(limit).map(TokenSuggestion.existing)
        }
        let starting = available.filter { starts($0, with: query) }
        let containing = available.filter { !starts($0, with: query) && contains($0, query) }
        var entries = (starting + containing).prefix(limit).map(TokenSuggestion.existing)
        let isKnown = candidates.contains { same($0, query) } || chosen.contains { same($0, query) }
        if !isKnown {
            entries.append(createsMissing ? .create(query) : .add(query))
        }
        return entries
    }

    static func resolve(_ typed: String, candidates: [String]) -> String {
        let query = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        return candidates.first { same($0, query) } ?? query
    }

    static func same(_ first: String, _ second: String) -> Bool {
        first.compare(second, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }

    private static func starts(_ candidate: String, with query: String) -> Bool {
        candidate.range(of: query, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil
    }

    private static func contains(_ candidate: String, _ query: String) -> Bool {
        candidate.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }
}
