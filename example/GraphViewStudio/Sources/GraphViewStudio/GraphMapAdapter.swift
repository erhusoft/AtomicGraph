import Foundation

/// The studio edits ``ProjectMap``; it is an adapter over the neutral ``GraphDocument``, and converting either way
/// keeps everything.
///
/// A neutral node becomes a `file` or `function` map node when its type is the built-in one and it has a source
/// path, and a `custom` node otherwise; its type is stored when it is not the kind's default. A `contains` link from
/// a file to one of its functions and a `calls` link between functions keep their map kinds; any other link is a
/// `connection` that remembers its type.
extension ProjectMap {
    private static let reservedProperties: Set<String> = ["inputs", "output", "unresolvedCalls"]

    static func defaultType(for kind: Node.Kind) -> String {
        switch kind {
        case .file: GraphBuiltins.file.id
        case .function: GraphBuiltins.function.id
        case .custom: GraphBuiltins.node.id
        }
    }

    init(document: GraphDocument) throws {
        try document.validate()
        var nodes: [Node] = []
        nodes.reserveCapacity(document.nodes.count)
        for node in document.nodes {
            let path = node.source?.path ?? ""
            let kind: Node.Kind = switch node.type {
            case GraphBuiltins.file.id where !path.isEmpty && node.source?.line == nil: .file
            case GraphBuiltins.function.id where !path.isEmpty: .function
            default: .custom
            }
            let extra = node.properties.filter { !Self.reservedProperties.contains($0.key) }
            nodes.append(Node(id: node.id, kind: kind, name: node.label, path: path, line: node.source?.line,
                              documentation: node.summary, inputs: node.properties["inputs"] ?? [],
                              output: node.properties["output"]?.first,
                              unresolvedCalls: node.properties["unresolvedCalls"] ?? [], module: node.group,
                              x: node.x, y: node.y, colorHex: node.colorHex, symbolName: node.symbol,
                              type: node.type == Self.defaultType(for: kind) ? nil : node.type,
                              properties: extra.isEmpty ? nil : extra))
        }
        let byID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        var edges: [Edge] = []
        edges.reserveCapacity(document.links.count)
        for link in document.links {
            let from = byID[link.from], to = byID[link.to]
            if link.type == GraphBuiltins.contains.id, link.label == nil, from?.kind == .file, to?.kind == .function,
               from?.path == to?.path {
                edges.append(Edge(from: link.from, to: link.to, kind: .contains,
                                  sourcePort: link.sourcePort, targetPort: link.targetPort))
            } else if link.type == GraphBuiltins.calls.id, link.label == GraphBuiltins.callLabel,
                      from?.kind == .function, to?.kind == .function {
                edges.append(Edge(from: link.from, to: link.to, kind: .candidateCall,
                                  sourcePort: link.sourcePort, targetPort: link.targetPort))
            } else if link.type == GraphBuiltins.calls.id, link.label == GraphBuiltins.certainCallLabel,
                      from?.kind == .function, to?.kind == .function {
                edges.append(Edge(from: link.from, to: link.to, kind: .candidateCall, label: link.label,
                                  sourcePort: link.sourcePort, targetPort: link.targetPort))
            } else {
                edges.append(Edge(from: link.from, to: link.to, kind: .connection, label: link.label,
                                  type: link.type == GraphBuiltins.connection.id ? nil : link.type,
                                  sourcePort: link.sourcePort, targetPort: link.targetPort))
            }
        }
        self.init(version: 1, project: document.title, nodes: nodes, edges: edges,
                  editable: nil, sourceDirectory: document.origin,
                  nodeTypes: document.nodeTypes, linkTypes: document.linkTypes)
        try validate()
    }

    func nodeType(of node: Node) -> String { node.type ?? Self.defaultType(for: node.kind) }

    func linkType(of edge: Edge) -> String {
        switch edge.kind {
        case .contains: GraphBuiltins.contains.id
        case .candidateCall: GraphBuiltins.calls.id
        case .connection: edge.type ?? GraphBuiltins.connection.id
        }
    }

    /// The declared node types, plus any built-in type the nodes use without declaring it.
    var resolvedNodeTypes: [GraphNodeType] {
        var types = nodeTypes ?? []
        let used = Set(nodes.map(nodeType(of:)))
        for builtin in GraphBuiltins.nodeTypes where used.contains(builtin.id) && !types.contains(where: { $0.id == builtin.id }) {
            types.append(builtin)
        }
        return types
    }

    var resolvedLinkTypes: [GraphLinkType] {
        var types = linkTypes ?? []
        let used = Set(edges.map(linkType(of:)))
        for builtin in GraphBuiltins.linkTypes where used.contains(builtin.id) && !types.contains(where: { $0.id == builtin.id }) {
            types.append(builtin)
        }
        return types
    }
}

extension GraphDocument {
    init(map: ProjectMap) {
        let nodes = map.nodes.map { node -> GraphNode in
            var properties = node.properties ?? [:]
            if !node.inputs.isEmpty { properties["inputs"] = node.inputs }
            if let output = node.output { properties["output"] = [output] }
            if !node.unresolvedCalls.isEmpty { properties["unresolvedCalls"] = node.unresolvedCalls }
            return GraphNode(id: node.id, label: node.name, type: map.nodeType(of: node), group: node.module,
                             summary: node.documentation,
                             source: node.path.isEmpty ? nil : GraphSourceLocation(path: node.path, line: node.line),
                             properties: properties, x: node.x, y: node.y, colorHex: node.colorHex, symbol: node.symbolName)
        }
        let links = map.edges.map { edge in
            GraphLink(from: edge.from, to: edge.to, type: map.linkType(of: edge),
                      label: edge.kind == .candidateCall ? (edge.label ?? GraphBuiltins.callLabel) : edge.label,
                      sourcePort: edge.sourcePort, targetPort: edge.targetPort)
        }
        self.init(title: map.project, origin: map.sourceDirectory, nodeTypes: map.resolvedNodeTypes,
                  linkTypes: map.resolvedLinkTypes, nodes: nodes, links: links)
    }
}
