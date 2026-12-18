import AppKit

struct ProjectGraphDisplay: Equatable {
    let map: ProjectMap
    let nodesByID: [String: ProjectMap.Node]
    let fileByPath: [String: String]
    let nodeTypes: [String: GraphNodeType]
    let linkTypes: [String: GraphLinkType]

    init(map: ProjectMap) {
        self.map = map
        nodeTypes = Dictionary(map.resolvedNodeTypes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        linkTypes = Dictionary(map.resolvedLinkTypes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        nodesByID = Dictionary(uniqueKeysWithValues: map.nodes.map { ($0.id, $0) })
        fileByPath = Dictionary(map.nodes.filter { $0.kind == .file }.map { ($0.path, $0.id) }, uniquingKeysWith: { first, _ in first })
    }

    /// Detail types that start hidden: there are many of them and they rarely carry the structure.
    static let detailTypes: Set<String> = ["property", "case", "initializer", "subscript", "deinit", "typealias", "associatedtype",
                                           SwiftCodeGraphSource.externalType.id]

    /// The detail types this map has.
    var defaultHiddenTypes: Set<String> {
        Self.detailTypes.intersection(map.nodes.map(map.nodeType(of:)))
    }

    /// Every type the map uses, with how many nodes have it, in declaration order.
    var typeCounts: [(type: GraphNodeType, count: Int)] {
        var counts: [String: Int] = [:]
        for node in map.nodes { counts[map.nodeType(of: node), default: 0] += 1 }
        return map.resolvedNodeTypes.compactMap { type in counts[type.id].map { (type, $0) } }
    }

    /// Every link type the map uses, with how many links have it, in declaration order.
    var linkTypeCounts: [(type: GraphLinkType, count: Int)] {
        var counts: [String: Int] = [:]
        for edge in map.edges { counts[map.linkType(of: edge), default: 0] += 1 }
        return map.resolvedLinkTypes.compactMap { type in counts[type.id].map { (type, $0) } }
    }

    func graph(focusing functionID: String? = nil, allNodes: Bool = false, hiddenTypes: Set<String> = [],
               hiddenLinkTypes: Set<String> = []) -> (nodes: [CallMapNode], edges: [CallMapEdge], modules: [String]) {
        let shown = hiddenLinkTypes.isEmpty ? map.edges : map.edges.filter { !hiddenLinkTypes.contains(map.linkType(of: $0)) }
        let result = unfilteredGraph(focusing: functionID, allNodes: allNodes, edges: shown)
        guard !hiddenTypes.isEmpty else { return (laidOut(result.nodes, edges: result.edges), result.edges, result.modules) }
        let nodes = result.nodes.filter { nodesByID[$0.id].map { !hiddenTypes.contains(map.nodeType(of: $0)) } ?? true }
        let ids = Set(nodes.map(\.id))
        let edges = result.edges.filter { ids.contains($0.from) && ids.contains($0.to) }
        return (laidOut(nodes, edges: edges), edges, Array(Set(nodes.map(\.moduleName))).sorted())
    }

    /// The room a node takes in the module blocks, with the space its links and label need.
    static let layoutCell = CGSize(width: 338, height: 158)

    /// Places the nodes that have no saved position in one compact block per module (``ModuleBlockLayout``), below
    /// the nodes placed by hand when there are some. Nodes with a saved position keep it.
    private func laidOut(_ nodes: [CallMapNode], edges: [CallMapEdge]) -> [CallMapNode] {
        func isSaved(_ node: CallMapNode) -> Bool { nodesByID[node.id].map { $0.x != nil && $0.y != nil } ?? true }
        let free = nodes.filter { !isSaved($0) }
        guard !free.isEmpty else { return nodes }
        let layout = ModuleBlockLayout.layout(free.map { .init(id: $0.id, module: $0.moduleName) },
                                              links: edges.map { ($0.from, $0.to) }, cell: Self.layoutCell)
        let savedBottom = nodes.filter(isSaved).map(\.position.y).max()
        let shift = savedBottom.map { $0 + Self.layoutCell.height + ModuleBlockLayout.gap - ModuleBlockLayout.origin.y } ?? 0
        return nodes.map { node in
            guard !isSaved(node), let point = layout.positions[node.id] else { return node }
            let position = NSPoint(x: point.x, y: point.y + shift)
            return CallMapNode(id: node.id, title: node.title, subtitle: node.subtitle, layer: node.layer,
                               moduleName: node.moduleName, filePath: node.filePath, perfBadge: node.perfBadge,
                               summary: node.summary, position: position, defaultPosition: position,
                               colorOverride: node.colorOverride, symbolOverride: node.symbolOverride)
        }
    }

    private func unfilteredGraph(focusing functionID: String?, allNodes: Bool,
                                 edges: [ProjectMap.Edge]) -> (nodes: [CallMapNode], edges: [CallMapEdge], modules: [String]) {
        let visible: [ProjectMap.Node]
        var connections = Set<CallMapEdge>()
        var allConnections: [CallMapEdge] = []
        if allNodes {
            visible = map.nodes
            allConnections = edges.map { edge in
                let label = edge.label ?? (edge.kind == .candidateCall ? "possible call" : (edge.kind == .contains ? "contains" : edge.type ?? ""))
                return .init(from: edge.from, to: edge.to, label: label, sourcePort: edge.sourcePort, targetPort: edge.targetPort)
            }
        } else if let functionID, nodesByID[functionID]?.kind == .function {
            let calls = edges.filter { ($0.kind == .candidateCall || $0.kind == .connection) && ($0.from == functionID || $0.to == functionID) }
            var ids = Set(calls.flatMap { [$0.from, $0.to] })
            ids.insert(functionID)
            if let node = nodesByID[functionID], let file = fileByPath[node.path] {
                ids.insert(file)
                connections.insert(.init(from: file, to: functionID, label: "contains"))
            }
            visible = map.nodes.filter { ids.contains($0.id) }
            for edge in calls {
                connections.insert(.init(from: edge.from, to: edge.to, label: edge.label ?? (edge.kind == .candidateCall ? "possible call" : "")))
            }
        } else {
            // Files, and nodes drawn by hand (declarations have a source path).
            visible = map.nodes.filter {
                $0.kind == .file || ($0.kind == .custom && $0.path.isEmpty && map.nodeType(of: $0) != SwiftCodeGraphSource.externalType.id)
            }
            let visibleIDs = Set(visible.map(\.id))
            for edge in edges where edge.kind == .connection && visibleIDs.contains(edge.from) && visibleIDs.contains(edge.to) {
                connections.insert(.init(from: edge.from, to: edge.to, label: edge.label ?? "",
                                         sourcePort: edge.sourcePort, targetPort: edge.targetPort))
            }
            for edge in edges where edge.kind == .candidateCall {
                guard let caller = nodesByID[edge.from], let callee = nodesByID[edge.to],
                      let from = fileByPath[caller.path], let to = fileByPath[callee.path], from != to else { continue }
                connections.insert(.init(from: from, to: to, label: "possible call"))
            }
        }
        let modules = Array(Set(visible.map(module(for:)))).sorted()
        var counts: [String: Int] = [:]
        let nodes = visible.map { node in
            let module = module(for: node)
            let index = counts[module, default: 0]
            counts[module] = index + 1
            let column = modules.firstIndex(of: module) ?? 0
            let position = node.x.flatMap { x in node.y.map { NSPoint(x: x, y: $0) } }
                ?? NSPoint(x: 70 + CGFloat(column) * 338, y: 100 + CGFloat(index) * 158)
            let type = nodeTypes[map.nodeType(of: node)]
            return CallMapNode(
                id: node.id, title: node.name, subtitle: type?.name ?? "Node",
                layer: NodeAppearance.layer(for: module), moduleName: module, filePath: node.path,
                perfBadge: node.line.map { "line \($0)" } ?? "File",
                summary: node.documentation ?? "No documentation provided.",
                position: position, defaultPosition: position,
                colorOverride: (node.colorHex ?? type?.colorHex).flatMap(NodeAppearance.color(from:)),
                symbolOverride: node.symbolName ?? type?.symbol
            )
        }
        let edges = allNodes ? allConnections : Array(connections)
        return (nodes, edges.sorted { ($0.from, $0.to, $0.label) < ($1.from, $1.to, $1.label) }, modules)
    }

    /// The shape of a node, from its type.
    func shape(forNode id: String) -> GraphNodeShape {
        nodesByID[id].flatMap { nodeTypes[map.nodeType(of: $0)]?.shape } ?? .circle
    }

    /// Every node's shape that is not a circle, for the force graph.
    var nodeShapes: [String: GraphNodeShape] {
        var shapes: [String: GraphNodeShape] = [:]
        for node in map.nodes {
            if let shape = nodeTypes[map.nodeType(of: node)]?.shape, shape != .circle { shapes[node.id] = shape }
        }
        return shapes
    }

    /// How a link between two nodes is drawn, from the type of the first map edge between them.
    func linkStyle(from: String, to: String) -> GraphLinkType? {
        map.edges.first { $0.from == from && $0.to == to }.flatMap { linkTypes[map.linkType(of: $0)] }
    }

    /// The styles of links whose type has a color or a dash, keyed by ``ForceGraphView/linkKey(_:_:)``.
    var linkStyles: [String: GraphLinkType] {
        var styles: [String: GraphLinkType] = [:]
        for edge in map.edges {
            guard let type = linkTypes[map.linkType(of: edge)], type.colorHex != nil || type.dashed else { continue }
            let key = ForceGraphView.linkKey(edge.from, edge.to)
            if styles[key] == nil { styles[key] = type }
        }
        return styles
    }

    var statistics: MapStatistics {
        // One pass over each list, without building the filtered lists (the caption is redrawn on every rebuild).
        var counts: [String: Int] = [:]
        var unresolved = 0
        for node in map.nodes {
            counts[map.nodeType(of: node), default: 0] += 1
            unresolved += node.unresolvedCalls.count
        }
        var callLinks = 0, ambiguous = 0
        for edge in map.edges where map.linkType(of: edge) == GraphBuiltins.calls.id {
            callLinks += 1
            if (edge.label ?? GraphBuiltins.callLabel) == GraphBuiltins.callLabel { ambiguous += 1 }
        }
        return MapStatistics(project: map.project, counts: counts, callLinks: callLinks, ambiguousCallLinks: ambiguous,
                             unresolvedCalls: unresolved, callResolution: map.callResolution)
    }

    private func module(for node: ProjectMap.Node) -> String {
        node.module ?? ProjectMap.moduleName(forPath: node.path)
    }
}

/// What a map holds, and how much of its call graph is guesswork.
struct MapStatistics: Equatable {
    let project: String
    /// Nodes per type id.
    let counts: [String: Int]
    let callLinks: Int
    /// Call links from a call that stays ambiguous: it may mean any of several declarations.
    let ambiguousCallLinks: Int
    /// Called names that resolve to nothing in the map (the standard library, closures, enum cases…), per caller.
    let unresolvedCalls: Int
    /// Where the calls come from, when the map records it.
    var callResolution: CallResolution? = nil

    func count(of type: String) -> Int { counts[type, default: 0] }

    /// Every node that is not a file, a type from outside the project or a node drawn by hand.
    var declarations: Int {
        let others: Set<String> = [GraphBuiltins.file.id, GraphBuiltins.node.id, SwiftCodeGraphSource.externalType.id]
        return counts.filter { !others.contains($0.key) }.values.reduce(0, +)
    }

    var caption: String {
        var parts = [project]
        if declarations > 0 { parts.append("\(declarations) declarations") }
        if callLinks > 0 {
            let percent = Int((Double(ambiguousCallLinks) / Double(callLinks) * 100).rounded())
            let source = callResolution.map { " (\($0.title.lowercased()))" } ?? ""
            parts.append("\(callLinks) call links, \(percent)% ambiguous" + source)
        }
        return parts.joined(separator: "  •  ")
    }
}
