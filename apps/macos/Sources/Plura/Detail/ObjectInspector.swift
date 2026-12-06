import PluraCore
import SwiftUI

struct ObjectInspector: View {
    let editor: ObjectEditorModel
    let detail: ObjectDetail

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 6) {
                    PanelHeader(title: String(localized: "Local graph"))
                    LocalGraph(objectID: detail.id, editor: editor)
                }
                BacklinksPanel(editor: editor, detail: detail)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct LocalGraph: View {
    let objectID: String
    let editor: ObjectEditorModel
    @Environment(AppModel.self) private var model
    @State private var data: GraphData?

    private static let nodeLimit: UInt32 = 2000

    var body: some View {
        Group {
            if let data, data.nodes.count > 1 {
                GraphView(data: data, highlightedID: objectID, showsControls: false) { target in
                    guard target != objectID else {
                        return
                    }
                    Task {
                        await editor.flush()
                        await model.open(objectID: target)
                    }
                }
            } else if data != nil {
                Text("Nothing links here yet.")
                    .font(.callout)
                    .foregroundStyle(Palette.textTertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Color.clear
            }
        }
        .frame(height: 220)
        .frame(maxWidth: .infinity)
        .background(Palette.sunken, in: RoundedRectangle(cornerRadius: Metrics.cornerMedium, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Metrics.cornerMedium, style: .continuous)
                .strokeBorder(Palette.line, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: Metrics.cornerMedium, style: .continuous))
        .task(id: model.objectsVersion) {
            await load()
        }
    }

    private func load() async {
        guard let client = model.client else {
            return
        }
        let limit = Self.nodeLimit
        let whole = try? await client.perform { try $0.graph(nodeLimit: limit) }
        guard let whole, !Task.isCancelled else {
            return
        }
        let neighborhood = Self.neighborhood(of: objectID, in: whole)
        if neighborhood != data {
            data = neighborhood
        }
    }

    nonisolated static func neighborhood(of objectID: String, in graph: GraphData) -> GraphData {
        var members: Set<String> = [objectID]
        for edge in graph.edges {
            if edge.source == objectID {
                members.insert(edge.target)
            } else if edge.target == objectID {
                members.insert(edge.source)
            }
        }
        let nodes = graph.nodes.filter { members.contains($0.id) }
        let present = Set(nodes.map(\.id))
        let edges = graph.edges.filter { present.contains($0.source) && present.contains($0.target) }
        return GraphData(nodes: nodes, edges: edges, totalNodes: UInt64(nodes.count))
    }
}
