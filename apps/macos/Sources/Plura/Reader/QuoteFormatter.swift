import Foundation

nonisolated enum QuoteFormatter {
    private static let ligatures: [Character: String] = [
        "\u{FB00}": "ff",
        "\u{FB01}": "fi",
        "\u{FB02}": "fl",
        "\u{FB03}": "ffi",
        "\u{FB04}": "ffl",
        "\u{FB05}": "st",
        "\u{FB06}": "st",
    ]

    static func normalized(_ text: String) -> String {
        var expanded = ""
        expanded.reserveCapacity(text.count)
        for character in text where character != "\u{00AD}" {
            if let replacement = ligatures[character] {
                expanded += replacement
            } else {
                expanded.append(character)
            }
        }
        return expanded
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    static func block(text: String, pageNumber: Int) -> String {
        "> \(normalized(text))\n\n(p. \(pageNumber))"
    }

    static func appending(_ block: String, to body: String) -> String {
        var kept = Substring(body)
        while let last = kept.last, last.isWhitespace {
            kept = kept.dropLast()
        }
        if kept.isEmpty {
            return block + "\n"
        }
        return kept + "\n\n" + block + "\n"
    }
}
