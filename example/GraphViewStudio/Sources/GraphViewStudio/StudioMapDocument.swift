import AppKit

@MainActor
final class StudioMapDocument {
    private(set) var map: ProjectMap
    private(set) var url: URL?
    private var savedMap: ProjectMap?
    private var savedData: Data?
    /// Whether the file is a neutral graph (`graphviewstudio.graph`) rather than a project map; saving keeps it.
    private(set) var isNeutralGraph = false

    private init(map: ProjectMap, url: URL?, savedData: Data?) {
        self.map = map
        self.url = url
        self.savedData = savedData
        savedMap = savedData == nil ? nil : map
    }

    static func newMap() -> StudioMapDocument {
        var map = ProjectMap(version: 1, project: "Untitled Map", nodes: [], edges: [])
        map.editable = true
        return StudioMapDocument(map: map, url: nil, savedData: nil)
    }

    static func open(at url: URL) throws -> StudioMapDocument {
        let data = try Data(contentsOf: url)
        if GraphJSON.isGraph(data) {
            let document = StudioMapDocument(map: try ProjectMap(document: GraphJSON.decode(data)), url: url, savedData: data)
            document.isNeutralGraph = true
            return document
        }
        let map = try JSONDecoder().decode(ProjectMap.self, from: data)
        try map.validate()
        return StudioMapDocument(map: map, url: url, savedData: data)
    }

    static func generated(_ map: ProjectMap) throws -> StudioMapDocument {
        try map.validate()
        return StudioMapDocument(map: map, url: nil, savedData: nil)
    }

    var isEdited: Bool { savedMap != map }

    func addNode(title: String, module: String, documentation: String,
                 colorHex: String? = nil, symbolName: String? = nil) throws -> String {
        try validate(title: title, module: module)
        try NodeAppearance.validate(colorHex: colorHex, symbolName: symbolName)
        let id = UUID().uuidString
        let position = Double(map.nodes.count) * 158
        map.nodes.append(.init(id: id, kind: .custom, name: title.trimmingCharacters(in: .whitespacesAndNewlines),
                               path: "", line: nil, documentation: documentation, inputs: [], output: nil,
                               unresolvedCalls: [], module: module.trimmingCharacters(in: .whitespacesAndNewlines),
                               x: 100 + position, y: 120 + position, colorHex: colorHex, symbolName: symbolName))
        map.editable = true
        return id
    }

    func updateNode(_ id: String, title: String, module: String, documentation: String,
                    colorHex: String? = nil, symbolName: String? = nil) throws {
        try validate(title: title, module: module)
        guard let index = map.nodes.firstIndex(where: { $0.id == id }) else {
            throw ProjectMap.MapError.invalid("The selected node no longer exists.")
        }
        try NodeAppearance.validate(colorHex: colorHex,
                                    symbolName: symbolName == map.nodes[index].symbolName ? nil : symbolName)
        map.nodes[index].name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        map.nodes[index].module = module.trimmingCharacters(in: .whitespacesAndNewlines)
        map.nodes[index].documentation = documentation
        map.nodes[index].colorHex = colorHex
        map.nodes[index].symbolName = symbolName
        map.editable = true
    }

    func updateAppearance(_ id: String, colorHex: String? = nil, symbolName: String? = nil) throws {
        guard let index = map.nodes.firstIndex(where: { $0.id == id }) else {
            throw ProjectMap.MapError.invalid("The selected node no longer exists.")
        }
        try NodeAppearance.validate(colorHex: colorHex, symbolName: symbolName)
        if let colorHex { map.nodes[index].colorHex = colorHex }
        if let symbolName { map.nodes[index].symbolName = symbolName }
        map.editable = true
    }

    /// Changes how every node of a type looks.
    func updateNodeType(_ id: String, colorHex: String?, shape: GraphNodeShape, symbol: String?) throws {
        var types = map.resolvedNodeTypes
        guard let index = types.firstIndex(where: { $0.id == id }) else {
            throw ProjectMap.MapError.invalid("The node type “\(id)” does not exist.")
        }
        try NodeAppearance.validate(colorHex: colorHex, symbolName: symbol == types[index].symbol ? nil : symbol)
        types[index].colorHex = colorHex
        types[index].shape = shape
        types[index].symbol = symbol
        var changed = map
        changed.nodeTypes = types
        changed.linkTypes = map.resolvedLinkTypes
        changed.editable = true
        try changed.validate()
        map = changed
    }

    /// Gives a node another declared type.
    func setNodeType(_ nodeID: String, to typeID: String) throws {
        guard let index = map.nodes.firstIndex(where: { $0.id == nodeID }) else {
            throw ProjectMap.MapError.invalid("The selected node no longer exists.")
        }
        var changed = map
        changed.nodeTypes = map.resolvedNodeTypes
        guard changed.nodeTypes?.contains(where: { $0.id == typeID }) == true else {
            throw ProjectMap.MapError.invalid("The node type “\(typeID)” does not exist.")
        }
        let node = changed.nodes[index]
        changed.nodes[index].type = typeID == ProjectMap.defaultType(for: node.kind) ? nil : typeID
        changed.editable = true
        try changed.validate()
        map = changed
    }

    func moveNode(_ id: String, to position: NSPoint) throws {
        guard position.x.isFinite, position.y.isFinite,
              let index = map.nodes.firstIndex(where: { $0.id == id }) else {
            throw ProjectMap.MapError.invalid("The node or its position is invalid.")
        }
        map.nodes[index].x = Double(position.x)
        map.nodes[index].y = Double(position.y)
        map.editable = true
    }

    func removeNode(_ id: String) throws {
        guard let node = map.nodes.first(where: { $0.id == id }) else {
            throw ProjectMap.MapError.invalid("The selected node no longer exists.")
        }
        var removed: Set<String> = [id]
        if node.kind == .file {
            // Every declaration read from the file goes with it.
            removed.formUnion(map.nodes.filter { $0.kind != .file && !$0.path.isEmpty && $0.path == node.path }.map(\.id))
        }
        map.nodes.removeAll { removed.contains($0.id) }
        map.edges.removeAll { removed.contains($0.from) || removed.contains($0.to) }
        // A member's row goes with the member; links to it fall back to the whole card.
        for index in map.edges.indices {
            if let port = map.edges[index].sourcePort, removed.contains(port) { map.edges[index].sourcePort = nil }
            if let port = map.edges[index].targetPort, removed.contains(port) { map.edges[index].targetPort = nil }
        }
        map.editable = true
    }

    /// Adds a row to a node's card that links can be wired to, for maps drawn by hand.
    func addPort(to nodeID: String, named name: String) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ProjectMap.MapError.invalid("The port needs a name.") }
        guard let index = map.nodes.firstIndex(where: { $0.id == nodeID }) else {
            throw ProjectMap.MapError.invalid("The selected node no longer exists.")
        }
        var properties = map.nodes[index].properties ?? [:]
        var ports = properties[CardPortLayout.portsProperty] ?? []
        guard !ports.contains(trimmed) else { throw ProjectMap.MapError.invalid("“\(trimmed)” is already a port of this node.") }
        ports.append(trimmed)
        properties[CardPortLayout.portsProperty] = ports
        map.nodes[index].properties = properties
        map.editable = true
        return CardPortLayout.manualPortID(trimmed)
    }

    func connect(from: String, to: String, label: String?, sourcePort: String? = nil, targetPort: String? = nil) throws {
        guard map.nodes.contains(where: { $0.id == from }), map.nodes.contains(where: { $0.id == to }) else {
            throw ProjectMap.MapError.invalid("Both connection endpoints must exist.")
        }
        let edge = ProjectMap.Edge(from: from, to: to, kind: .connection, label: label,
                                   sourcePort: sourcePort, targetPort: targetPort)
        guard !map.edges.contains(edge) else {
            throw ProjectMap.MapError.invalid("This connection already exists.")
        }
        map.edges.append(edge)
        map.editable = true
    }

    func removeConnection(_ edge: ProjectMap.Edge) throws {
        guard let index = map.edges.firstIndex(of: edge) else {
            throw ProjectMap.MapError.invalid("The selected connection no longer exists.")
        }
        map.edges.remove(at: index)
        map.editable = true
    }

    func updateConnection(_ edge: ProjectMap.Edge, from: String, to: String, label: String) throws {
        guard let index = map.edges.firstIndex(of: edge), edge.kind != .contains else {
            throw ProjectMap.MapError.invalid("The selected connection cannot be edited.")
        }
        // Rows belong to their nodes, so they stay only while the link keeps both ends.
        let keepsEnds = from == edge.from && to == edge.to
        let updated = ProjectMap.Edge(from: from, to: to, kind: edge.kind, label: label,
                                      sourcePort: keepsEnds ? edge.sourcePort : nil, targetPort: keepsEnds ? edge.targetPort : nil)
        guard updated == edge || !map.edges.contains(updated) else {
            throw ProjectMap.MapError.invalid("This connection already exists.")
        }
        var changed = map
        changed.edges[index] = updated
        changed.editable = true
        try changed.validate()
        map = changed
    }

    func replaceWithGenerated(_ replacement: ProjectMap) throws {
        try replacement.validate()
        map = replacement
    }

    func save(to destination: URL) throws {
        try map.validate()
        if destination.standardizedFileURL == url?.standardizedFileURL, let savedData {
            guard try Data(contentsOf: destination) == savedData else {
                throw ProjectMap.MapError.invalid("The map was changed outside GraphViewStudio. Use Save As to preserve both versions.")
            }
        }
        let data: Data
        if isNeutralGraph || destination.lastPathComponent.hasSuffix(".graph.json") {
            data = try GraphJSON.encode(GraphDocument(map: map))
        } else {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            data = try encoder.encode(map)
        }
        try data.write(to: destination, options: .atomic)
        url = destination
        savedMap = map
        savedData = data
    }

    private func validate(title: String, module: String) throws {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !module.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ProjectMap.MapError.invalid("Node title and module cannot be empty.")
        }
    }
}
