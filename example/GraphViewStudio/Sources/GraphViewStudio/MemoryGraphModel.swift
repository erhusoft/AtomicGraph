import Foundation
import AtomicGraph

/// How a node relates to the focused node in the memory graph.
enum MemoryGraphRole: Equatable {
    case focus
    case incoming
    case outgoing
    case both
}

struct MemoryGraphColumn: Equatable {
    /// Negative columns hold callers (distance to the focus), positive columns hold callees.
    let index: Int
    let ids: [String]
    let overflow: Int
}

struct MemoryGraphLink: Equatable {
    let from: String
    let to: String
    let label: String
}

struct MemoryGraphLayout: Equatable {
    var focus: String?
    var columns: [MemoryGraphColumn] = []
    var roles: [String: MemoryGraphRole] = [:]
    var links: [MemoryGraphLink] = []

    func column(_ index: Int) -> MemoryGraphColumn? { columns.first { $0.index == index } }
}

private struct MemoryGraphAdjacency: Equatable {
    var incoming: [String: [MemoryGraphLink]] = [:]
    var outgoing: [String: [MemoryGraphLink]] = [:]
    var titles: [String: String] = [:]
}

private struct MemoryGraphAdjacencyRule: Rule {
    let nodes: Attribute<[CallMapNode]>
    let edges: Attribute<[CallMapEdge]>

    var value: MemoryGraphAdjacency {
        var adjacency = MemoryGraphAdjacency()
        for node in nodes.value { adjacency.titles[node.id] = node.title }
        // Pairs of IDs, not joined strings: no string is built per link.
        struct Pair: Hashable { let from: String, to: String }
        var seen = Set<Pair>()
        for edge in edges.value where edge.from != edge.to {
            guard adjacency.titles[edge.from] != nil, adjacency.titles[edge.to] != nil,
                  seen.insert(Pair(from: edge.from, to: edge.to)).inserted else { continue }
            let link = MemoryGraphLink(from: edge.from, to: edge.to, label: edge.label)
            adjacency.outgoing[edge.from, default: []].append(link)
            adjacency.incoming[edge.to, default: []].append(link)
        }
        return adjacency
    }
}

private struct MemoryGraphLayoutRule: Rule {
    let adjacency: Attribute<MemoryGraphAdjacency>
    let focus: Attribute<String?>
    let depth: Attribute<Int>
    let limit: Attribute<Int>

    var value: MemoryGraphLayout {
        let adjacency = adjacency.value
        guard let focus = focus.value, adjacency.titles[focus] != nil else { return MemoryGraphLayout() }
        let depth = max(1, depth.value)
        // At full depth every column shows all its nodes: the point is to see the whole chain.
        let limit = depth == MemoryGraphModel.allDepth ? Int.max : max(1, limit.value)

        func distances(_ edges: [String: [MemoryGraphLink]], next: (MemoryGraphLink) -> String) -> [String: Int] {
            var result: [String: Int] = [focus: 0]
            var queue = [focus]
            var cursor = 0
            while cursor < queue.count {
                let id = queue[cursor]
                cursor += 1
                let distance = result[id]!
                guard distance < depth else { continue }
                for link in edges[id, default: []] {
                    let neighbor = next(link)
                    if result[neighbor] == nil {
                        result[neighbor] = distance + 1
                        queue.append(neighbor)
                    }
                }
            }
            return result
        }
        let up = distances(adjacency.incoming) { $0.from }
        let down = distances(adjacency.outgoing) { $0.to }
        var layout = MemoryGraphLayout(focus: focus)
        layout.roles[focus] = .focus
        var byColumn: [Int: [String]] = [:]
        for id in Set(up.keys).union(down.keys) where id != focus {
            let incoming = up[id], outgoing = down[id]
            switch (incoming, outgoing) {
            case let (i?, o?):
                layout.roles[id] = i == o ? .both : (i < o ? .incoming : .outgoing)
                byColumn[i <= o ? -i : o, default: []].append(id)
            case let (i?, nil):
                layout.roles[id] = .incoming
                byColumn[-i, default: []].append(id)
            case let (nil, o?):
                layout.roles[id] = .outgoing
                byColumn[o, default: []].append(id)
            default:
                break
            }
        }
        func degree(_ id: String) -> Int { adjacency.incoming[id, default: []].count + adjacency.outgoing[id, default: []].count }
        var placed: Set<String> = [focus]
        layout.columns.append(MemoryGraphColumn(index: 0, ids: [focus], overflow: 0))
        for index in byColumn.keys.sorted() {
            let ordered = byColumn[index]!.sorted {
                degree($0) != degree($1) ? degree($0) > degree($1) : (adjacency.titles[$0]!, $0) < (adjacency.titles[$1]!, $1)
            }
            let shown = Array(ordered.prefix(limit))
            placed.formUnion(shown)
            layout.columns.append(MemoryGraphColumn(index: index, ids: shown, overflow: ordered.count - shown.count))
        }
        layout.columns.sort { $0.index < $1.index }
        for id in placed {
            for link in adjacency.outgoing[id, default: []] where placed.contains(link.to) {
                layout.links.append(link)
            }
        }
        layout.links.sort { ($0.from, $0.to) < ($1.from, $1.to) }
        return layout
    }
}

/// The memory-graph view model: focus, depth and the column layout are attributes of an AtomicGraph graph,
/// so moving the focus re-runs only the layout while the adjacency stays cached.
@MainActor
final class MemoryGraphModel {
    /// The depth that follows callers and callees to the end of their chains, with no column limit.
    nonisolated static let allDepth = Int.max

    let graph: Graph
    private let subgraph: Subgraph
    private let nodesInput: Attribute<[CallMapNode]>
    private let edgesInput: Attribute<[CallMapEdge]>
    private let focusInput: Attribute<String?>
    private let depthInput: Attribute<Int>
    private let limitInput: Attribute<Int>
    private let layoutAttribute: Attribute<MemoryGraphLayout>

    init() {
        let graph = Graph()
        let subgraph = Subgraph(graph: graph)
        self.graph = graph
        self.subgraph = subgraph
        let attributes = subgraph.apply {
            let nodes = Attribute(value: [CallMapNode]())
            let edges = Attribute(value: [CallMapEdge]())
            let focus = Attribute(value: Optional<String>.none)
            let depth = Attribute(value: 1)
            let limit = Attribute(value: 12)
            let adjacency = Attribute(MemoryGraphAdjacencyRule(nodes: nodes, edges: edges))
            let layout = Attribute(MemoryGraphLayoutRule(adjacency: adjacency, focus: focus, depth: depth, limit: limit))
            return (nodes, edges, focus, depth, limit, layout)
        }
        (nodesInput, edgesInput, focusInput, depthInput, limitInput, layoutAttribute) = attributes
    }

    func setGraph(nodes: [CallMapNode], edges: [CallMapEdge]) {
        nodesInput.value = nodes
        edgesInput.value = edges
        if let focus = focusInput.value, !nodes.contains(where: { $0.id == focus }) { focusInput.value = nil }
    }

    var nodes: [CallMapNode] { nodesInput.value }
    var edges: [CallMapEdge] { edgesInput.value }

    var focusID: String? {
        get { focusInput.value }
        set { if newValue != focusInput.value { focusInput.value = newValue } }
    }

    var depth: Int {
        get { depthInput.value }
        set { if newValue != depthInput.value { depthInput.value = max(1, newValue) } }
    }

    var columnLimit: Int {
        get { limitInput.value }
        set { if newValue != limitInput.value { limitInput.value = max(1, newValue) } }
    }

    var layout: MemoryGraphLayout { layoutAttribute.value }
}
