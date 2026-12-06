import CoreGraphics
import Foundation
import PluraCore

@testable import Plura

enum CanvasSamples {
    static func node(
        _ id: String,
        kind: BoardNodeKind = .text,
        x: Int64 = 0,
        y: Int64 = 0,
        width: Int64 = 100,
        height: Int64 = 60,
        text: String? = nil,
        label: String? = nil,
        file: String? = nil,
        objectId: String? = nil,
        card: BoardCard? = nil
    ) -> BoardNode {
        BoardNode(
            id: id,
            kind: kind,
            x: x,
            y: y,
            width: width,
            height: height,
            color: nil,
            text: text ?? (kind == .text ? "" : nil),
            file: file,
            url: nil,
            label: label,
            objectId: objectId,
            stage: nil,
            card: card
        )
    }

    static func section(_ id: String, x: Int64, y: Int64, width: Int64, height: Int64) -> BoardNode {
        node(id, kind: .section, x: x, y: y, width: width, height: height, label: id)
    }

    static func edge(_ id: String, from: String, to: String, fromSide: String? = nil, toSide: String? = nil) -> BoardEdge {
        BoardEdge(id: id, fromNode: from, toNode: to, fromSide: fromSide, toSide: toSide, label: nil, color: nil)
    }

    static func sequentialIds(prefix: String = "new") -> @Sendable () -> String {
        let counter = Counter()
        return { "\(prefix)-\(counter.next())" }
    }

    static var metrics: BoardMetrics {
        BoardMetrics(
            objectCardWidth: 300,
            objectCardHeight: 130,
            textCardWidth: 260,
            textCardHeight: 120,
            sectionWidth: 380,
            sectionHeight: 640,
            sectionGap: 100,
            sectionPadding: 24,
            cardGap: 16
        )
    }

    static func factory(prefix: String = "new") -> BoardNodeFactory {
        BoardNodeFactory(metrics: metrics, makeId: sequentialIds(prefix: prefix))
    }
}

nonisolated final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }
}

final class CommitRecorder {
    private(set) var commits: [BoardContent] = []

    func record(_ nodes: [BoardNode], _ edges: [BoardEdge]) {
        commits.append(BoardContent(nodes: nodes, edges: edges))
    }
}

func makeTestUndoManager() -> UndoManager {
    let manager = UndoManager()
    manager.groupsByEvent = false
    return manager
}
