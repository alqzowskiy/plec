import CoreGraphics
import PluraCore

nonisolated enum SectionMembership {
    static func owners(of nodes: [BoardNode], frames: [CGRect]) -> [String: String] {
        let sectionIndices = nodes.indices.filter { nodes[$0].isSection }
        guard !sectionIndices.isEmpty else { return [:] }
        var owners: [String: String] = [:]
        for index in nodes.indices {
            let center = frames[index].center
            let ownArea = frames[index].area
            let isSection = nodes[index].isSection
            var best: Int?
            for candidate in sectionIndices where candidate != index {
                let candidateFrame = frames[candidate]
                guard candidateFrame.containsInclusive(center) else { continue }
                if isSection, candidateFrame.area <= ownArea { continue }
                if let current = best, frames[current].area <= candidateFrame.area { continue }
                best = candidate
            }
            if let best {
                owners[nodes[index].id] = nodes[best].id
            }
        }
        return owners
    }

    static func owners(of nodes: [BoardNode]) -> [String: String] {
        owners(of: nodes, frames: nodes.map(\.frame))
    }

    static func members(of sectionIds: Set<String>, owners: [String: String]) -> Set<String> {
        var children: [String: [String]] = [:]
        for (child, owner) in owners {
            children[owner, default: []].append(child)
        }
        var result: Set<String> = []
        var pending = Array(sectionIds)
        while let next = pending.popLast() {
            for child in children[next] ?? [] where !result.contains(child) {
                result.insert(child)
                pending.append(child)
            }
        }
        return result.subtracting(sectionIds)
    }
}
