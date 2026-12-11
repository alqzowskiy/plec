import Foundation
import PlecCore

final class NewObjectRequest {
    let objectType: ObjectType
    let fields: [TypeField]
    private(set) var isCancelled = false

    init(objectType: ObjectType, fields: [TypeField]) {
        self.objectType = objectType
        self.fields = fields
    }

    func cancel() {
        isCancelled = true
    }
}

nonisolated enum DraftTitle {
    static let limit = 80

    static func fromBody(_ body: String, requiresFinishedLine: Bool) -> String? {
        let lines = body.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard let index = lines.firstIndex(where: { !cleaned($0).isEmpty }) else {
            return nil
        }
        if requiresFinishedLine, index == lines.count - 1 {
            return nil
        }
        return shortened(cleaned(lines[index]))
    }

    static func cleaned(_ line: Substring) -> String {
        var text = String(line).replacing(#/!?\[\[([^\]|#]*)(?:#[^\]|]*)?(?:\|([^\]]*))?\]\]/#) { match in
            let shown = match.output.2.map(String.init) ?? ""
            guard shown.isEmpty else {
                return shown
            }
            return match.output.1.split(separator: "/").last.map(String.init) ?? ""
        }
        text = text.replacing(#/^\s*(?:#{1,6}\s+|>\s*|[-*+]\s+(?:\[[ xX]\]\s+)?|\d+[.)]\s+)+/#, with: "")
        for marker in ["**", "__", "`", "$"] {
            text = text.replacingOccurrences(of: marker, with: "")
        }
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func shortened(_ title: String) -> String {
        guard title.count > limit else {
            return title
        }
        let prefix = title.prefix(limit)
        if let space = prefix.lastIndex(of: " "), space > prefix.startIndex {
            return String(prefix[..<space])
        }
        return String(prefix)
    }
}
