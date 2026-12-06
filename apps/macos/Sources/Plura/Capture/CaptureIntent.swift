import Foundation

nonisolated struct CaptureIntent: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case idea(title: String, body: String)
        case paper(reference: String)
    }

    static let inboxTag = "inbox"
    static let titleLimit = 120

    var kind: Kind
    var tags: [String]

    enum PaperSource: Equatable, Sendable {
        case arxiv
        case doi
    }

    var paperSource: PaperSource? {
        guard case .paper(let reference) = kind else {
            return nil
        }
        return ArxivReference.identifier(in: reference) != nil ? .arxiv : .doi
    }

    var userTags: [String] {
        tags.filter { $0.lowercased() != Self.inboxTag }
    }

    static func parse(_ input: String) -> CaptureIntent? {
        let extracted = TagScanner.extract(from: input)
        let text = extracted.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            return nil
        }
        let tags = uniqueTags(extracted.tags + [inboxTag])
        if ArxivReference.identifier(in: text) != nil || DoiReference.identifier(in: text) != nil {
            return CaptureIntent(kind: .paper(reference: text), tags: tags)
        }
        let parts = splitIdea(text)
        return CaptureIntent(kind: .idea(title: parts.title, body: parts.body), tags: tags)
    }

    static func uniqueTags(_ tags: [String]) -> [String] {
        var seen: Set<String> = []
        var unique: [String] = []
        for tag in tags {
            let key = tag.lowercased()
            if seen.insert(key).inserted {
                unique.append(tag)
            }
        }
        return unique
    }

    private static func splitIdea(_ text: String) -> (title: String, body: String) {
        var lines = text
            .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map(String.init)
        let first = lines.removeFirst().trimmingCharacters(in: .whitespaces)
        let cut = cutTitle(first)
        if !cut.overflow.isEmpty {
            lines.insert(cut.overflow, at: 0)
        }
        let body = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return (cut.title, body)
    }

    private static func cutTitle(_ line: String) -> (title: String, overflow: String) {
        let characters = Array(line)
        guard characters.count > titleLimit else {
            return (line, "")
        }
        var boundary = titleLimit
        if !characters[titleLimit].isWhitespace,
            let space = characters[..<titleLimit].lastIndex(where: \.isWhitespace),
            space > 0
        {
            boundary = space
        }
        let title = String(characters[..<boundary]).trimmingCharacters(in: .whitespaces)
        let overflow = String(characters[boundary...]).trimmingCharacters(in: .whitespaces)
        return (title, overflow)
    }
}

nonisolated enum TagScanner {
    private static let closingPunctuation: Set<Character> = [
        ".", ",", ";", ":", "!", "?", ")", "]", "}", "\u{BB}", "\u{201D}", "\"", "'",
    ]

    static func extract(from input: String) -> (text: String, tags: [String]) {
        var tags: [String] = []
        var lines: [String] = []
        for line in input.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            lines.append(scan(Array(line), collecting: &tags))
        }
        return (lines.joined(separator: "\n"), tags)
    }

    static func isTagCharacter(_ character: Character) -> Bool {
        character == "-" || character == "_" || character == "/" || character.isLetter || character.isNumber
    }

    private static func scan(_ line: [Character], collecting tags: inout [String]) -> String {
        var output: [Character] = []
        var index = 0
        while index < line.count {
            let character = line[index]
            let startsWord = index == 0 || line[index - 1].isWhitespace
            guard character == "#", startsWord, let tag = tag(in: line, after: index) else {
                output.append(character)
                index += 1
                continue
            }
            tags.append(tag.name)
            index = tag.end
            let next = index < line.count ? line[index] : nil
            let endsWord = next == nil || next?.isWhitespace == true || closingPunctuation.contains(next ?? " ")
            guard endsWord else {
                continue
            }
            if output.last?.isWhitespace == true {
                output.removeLast()
            } else if output.isEmpty {
                while index < line.count, line[index].isWhitespace {
                    index += 1
                }
            }
        }
        return String(output)
    }

    private static func tag(in line: [Character], after hash: Int) -> (name: String, end: Int)? {
        var end = hash + 1
        while end < line.count, isTagCharacter(line[end]) {
            end += 1
        }
        let name = String(line[(hash + 1)..<end])
            .trimmingCharacters(in: CharacterSet(charactersIn: "-/"))
        return name.isEmpty ? nil : (name, end)
    }
}

nonisolated enum ArxivReference {
    static func identifier(in text: String) -> String? {
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else {
            return nil
        }
        var rest = Substring(text)
        for prefix in ["https://", "http://"] {
            rest = strip(prefix, from: rest)
        }
        for host in ["www.arxiv.org/", "export.arxiv.org/", "arxiv.org/"] {
            rest = strip(host, from: rest)
        }
        for prefix in ["abs/", "pdf/", "html/", "arxiv:"] {
            rest = strip(prefix, from: rest)
        }
        rest = rest.prefix { $0 != "?" && $0 != "#" }
        while rest.last == "/" {
            rest = rest.dropLast()
        }
        if rest.count >= 4, rest.suffix(4).lowercased() == ".pdf" {
            rest = rest.dropLast(4)
        }
        let identifier = withoutVersion(rest)
        return isNewStyle(identifier) || isOldStyle(identifier) ? String(identifier) : nil
    }

    private static func strip(_ prefix: String, from text: Substring) -> Substring {
        guard text.prefix(prefix.count).lowercased() == prefix else {
            return text
        }
        return text.dropFirst(prefix.count)
    }

    private static func withoutVersion(_ identifier: Substring) -> Substring {
        guard let marker = identifier.lastIndex(of: "v"), marker > identifier.startIndex else {
            return identifier
        }
        let digits = identifier[identifier.index(after: marker)...]
        guard !digits.isEmpty, digits.allSatisfy(isDigit) else {
            return identifier
        }
        return identifier[..<marker]
    }

    private static func isDigit(_ character: Character) -> Bool {
        ("0"..."9").contains(character)
    }

    private static func isNewStyle(_ identifier: Substring) -> Bool {
        let parts = identifier.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else {
            return false
        }
        return parts[0].count == 4 && parts[0].allSatisfy(isDigit)
            && (4...5).contains(parts[1].count) && parts[1].allSatisfy(isDigit)
    }

    private static func isOldStyle(_ identifier: Substring) -> Bool {
        let parts = identifier.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else {
            return false
        }
        let archive = parts[0]
        let archiveIsValid =
            !archive.isEmpty
            && archive.allSatisfy { $0.isASCII && ($0.isLetter || $0 == "-" || $0 == ".") }
        return archiveIsValid && parts[1].count == 7 && parts[1].allSatisfy(isDigit)
    }
}

nonisolated enum DoiReference {
    static func identifier(in text: String) -> String? {
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else {
            return nil
        }
        var rest = Substring(text)
        for prefix in ["https://", "http://"] {
            rest = strip(prefix, from: rest)
        }
        for host in ["dx.doi.org/", "www.doi.org/", "doi.org/"] {
            rest = strip(host, from: rest)
        }
        rest = strip("doi:", from: rest)
        while let last = rest.last, ".,;)]\"'".contains(last) {
            rest = rest.dropLast()
        }
        guard let slash = rest.firstIndex(of: "/") else {
            return nil
        }
        let registrant = rest[..<slash]
        let suffix = rest[rest.index(after: slash)...]
        guard registrant.hasPrefix("10.") else {
            return nil
        }
        let number = registrant.dropFirst(3)
        let parts = number.split(separator: ".", omittingEmptySubsequences: false)
        let valid =
            (4...9).contains(number.count)
            && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy { ("0"..."9").contains($0) } }
        return valid && !suffix.isEmpty ? String(rest) : nil
    }

    private static func strip(_ prefix: String, from text: Substring) -> Substring {
        guard text.prefix(prefix.count).lowercased() == prefix else {
            return text
        }
        return text.dropFirst(prefix.count)
    }
}
