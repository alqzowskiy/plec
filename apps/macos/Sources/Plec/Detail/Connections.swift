import Foundation
import PlecCore

nonisolated struct ConnectionRow: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let target: ObjectRef?
    let relationTypes: [RelationType]
    let isMentioned: Bool

    var isMissing: Bool {
        target == nil
    }
}

nonisolated enum Connections {
    static let relationTypes: [RelationType] = [.supports, .contradicts, .buildsOn, .partOf, .relatesTo]

    static func outgoing(links: [OutgoingLink], relations: [RelationView]) -> [ConnectionRow] {
        var order: [String] = []
        var rows: [String: ConnectionRow] = [:]
        for link in links {
            if let resolved = link.resolved {
                guard rows[resolved.id] == nil else {
                    continue
                }
                order.append(resolved.id)
                rows[resolved.id] = ConnectionRow(
                    id: resolved.id,
                    name: resolved.title,
                    target: resolved,
                    relationTypes: [],
                    isMentioned: true
                )
            } else if !isAttachment(link.target) {
                let key = "missing:" + normalized(displayName(of: link.target))
                guard rows[key] == nil else {
                    continue
                }
                order.append(key)
                rows[key] = ConnectionRow(
                    id: key,
                    name: displayName(of: link.target),
                    target: nil,
                    relationTypes: [],
                    isMentioned: true
                )
            }
        }
        for relation in relations {
            if let existing = rows[relation.targetId] {
                guard !existing.relationTypes.contains(relation.relationType) else {
                    continue
                }
                rows[relation.targetId] = ConnectionRow(
                    id: existing.id,
                    name: existing.name,
                    target: existing.target ?? relation.target,
                    relationTypes: existing.relationTypes + [relation.relationType],
                    isMentioned: existing.isMentioned
                )
            } else {
                order.append(relation.targetId)
                rows[relation.targetId] = ConnectionRow(
                    id: relation.targetId,
                    name: relation.target?.title ?? "",
                    target: relation.target,
                    relationTypes: [relation.relationType],
                    isMentioned: false
                )
            }
        }
        return order.compactMap { rows[$0] }
    }

    static func displayName(of target: String) -> String {
        let last = target.split(separator: "/").last.map(String.init) ?? target
        return last.trimmingCharacters(in: .whitespaces)
    }

    static func isAttachment(_ target: String) -> Bool {
        let lowered = target.lowercased()
        return MarkdownImageReference.isImagePath(target) || lowered.hasSuffix(".pdf") || lowered.hasSuffix(".canvas")
    }

    private static func normalized(_ target: String) -> String {
        target.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }
}
