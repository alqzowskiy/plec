import Foundation
import PlecCore

struct ListFilter: Equatable {
    let tags: [String]
    let text: String

    init(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        var tags: [String] = []
        var words: [String] = []
        for word in trimmed.split(whereSeparator: \.isWhitespace) {
            if word.count > 1, word.hasPrefix("#") {
                tags.append(String(word.dropFirst()))
            } else {
                words.append(String(word))
            }
        }
        self.tags = tags
        text = tags.isEmpty ? trimmed : words.joined(separator: " ")
    }

    var isEmpty: Bool {
        tags.isEmpty && text.isEmpty
    }

    func apply(to items: [ObjectSummary]) -> [ObjectSummary] {
        guard !isEmpty else {
            return items
        }
        return items.filter(matches)
    }

    func matches(_ item: ObjectSummary) -> Bool {
        let hasTags = tags.allSatisfy { wanted in
            item.tags.contains { $0.range(of: wanted, options: [.caseInsensitive, .anchored]) != nil }
        }
        return hasTags && (text.isEmpty || item.matches(text))
    }
}
