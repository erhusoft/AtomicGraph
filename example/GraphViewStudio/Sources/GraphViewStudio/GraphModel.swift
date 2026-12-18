import Foundation

/// The shape a node type is drawn with in the force graph.
enum GraphNodeShape: String, Codable, CaseIterable, Sendable {
    case circle, square, diamond, hexagon, triangle

    var title: String { rawValue.capitalized }
}

/// A kind of node, with how its nodes look unless a node overrides it.
struct GraphNodeType: Codable, Equatable, Sendable {
    var id: String
    var name: String
    /// `#RRGGBB`; `nil` uses the node's group color.
    var colorHex: String?
    var shape: GraphNodeShape
    /// An SF Symbol name; `nil` uses the default symbol for the group.
    var symbol: String?

    init(id: String, name: String, colorHex: String? = nil, shape: GraphNodeShape = .circle, symbol: String? = nil) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
        self.shape = shape
        self.symbol = symbol
    }

    private enum CodingKeys: String, CodingKey { case id, name, colorHex = "color", shape, symbol }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? id
        colorHex = try container.decodeIfPresent(String.self, forKey: .colorHex)
        shape = try container.decodeIfPresent(GraphNodeShape.self, forKey: .shape) ?? .circle
        symbol = try container.decodeIfPresent(String.self, forKey: .symbol)
    }
}

/// A kind of link, with how its links look.
struct GraphLinkType: Codable, Equatable, Sendable {
    var id: String
    var name: String
    var colorHex: String?
    var dashed: Bool
    var directed: Bool

    init(id: String, name: String, colorHex: String? = nil, dashed: Bool = false, directed: Bool = true) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
        self.dashed = dashed
        self.directed = directed
    }

    private enum CodingKeys: String, CodingKey { case id, name, colorHex = "color", dashed, directed }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? id
        colorHex = try container.decodeIfPresent(String.self, forKey: .colorHex)
        dashed = try container.decodeIfPresent(Bool.self, forKey: .dashed) ?? false
        directed = try container.decodeIfPresent(Bool.self, forKey: .directed) ?? true
    }
}

/// Where a node comes from in a file, when it has one.
struct GraphSourceLocation: Codable, Equatable, Hashable, Sendable {
    var path: String
    var line: Int?

    init(path: String, line: Int? = nil) {
        self.path = path
        self.line = line
    }
}

struct GraphNode: Codable, Equatable, Sendable {
    var id: String
    var label: String
    /// The id of a ``GraphNodeType`` declared by the document.
    var type: String
    /// What the node is grouped by (a module, a folder, a tag); `nil` lets the viewer pick one.
    var group: String?
    var summary: String?
    var source: GraphSourceLocation?
    /// Free-form facts from the source, such as a function's `inputs`.
    var properties: [String: [String]]
    var x: Double?
    var y: Double?
    /// Per-node appearance, over the type's.
    var colorHex: String?
    var symbol: String?

    init(id: String, label: String, type: String, group: String? = nil, summary: String? = nil,
         source: GraphSourceLocation? = nil, properties: [String: [String]] = [:], x: Double? = nil, y: Double? = nil,
         colorHex: String? = nil, symbol: String? = nil) {
        self.id = id
        self.label = label
        self.type = type
        self.group = group
        self.summary = summary
        self.source = source
        self.properties = properties
        self.x = x
        self.y = y
        self.colorHex = colorHex
        self.symbol = symbol
    }

    private enum CodingKeys: String, CodingKey { case id, label, type, group, summary, source, properties, x, y, colorHex = "color", symbol }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        label = try container.decodeIfPresent(String.self, forKey: .label) ?? id
        type = try container.decode(String.self, forKey: .type)
        group = try container.decodeIfPresent(String.self, forKey: .group)
        summary = try container.decodeIfPresent(String.self, forKey: .summary)
        source = try container.decodeIfPresent(GraphSourceLocation.self, forKey: .source)
        properties = try container.decodeIfPresent([String: [String]].self, forKey: .properties) ?? [:]
        x = try container.decodeIfPresent(Double.self, forKey: .x)
        y = try container.decodeIfPresent(Double.self, forKey: .y)
        colorHex = try container.decodeIfPresent(String.self, forKey: .colorHex)
        symbol = try container.decodeIfPresent(String.self, forKey: .symbol)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(label, forKey: .label)
        try container.encode(type, forKey: .type)
        try container.encodeIfPresent(group, forKey: .group)
        try container.encodeIfPresent(summary, forKey: .summary)
        try container.encodeIfPresent(source, forKey: .source)
        if !properties.isEmpty { try container.encode(properties, forKey: .properties) }
        try container.encodeIfPresent(x, forKey: .x)
        try container.encodeIfPresent(y, forKey: .y)
        try container.encodeIfPresent(colorHex, forKey: .colorHex)
        try container.encodeIfPresent(symbol, forKey: .symbol)
    }
}

struct GraphLink: Codable, Equatable, Hashable, Sendable {
    var from: String
    var to: String
    /// The id of a ``GraphLinkType`` declared by the document.
    var type: String
    var label: String?
    /// The row of the source card the link leaves from, in the Cards view; `nil` for the whole node.
    var sourcePort: String?
    /// The row of the target card the link arrives at; `nil` for the whole node.
    var targetPort: String?

    init(from: String, to: String, type: String, label: String? = nil, sourcePort: String? = nil, targetPort: String? = nil) {
        self.from = from
        self.to = to
        self.type = type
        self.label = label
        self.sourcePort = sourcePort
        self.targetPort = targetPort
    }
}

/// A graph that knows nothing about where it came from: Swift code, a JSON file and a folder of notes all produce
/// one of these (see ``GraphSource``), and the studio shows any of them.
struct GraphDocument: Codable, Equatable, Sendable {
    static let format = "graphviewstudio.graph"
    static let currentVersion = 1

    var format: String
    var version: Int
    var title: String
    /// Where the graph was read from (a folder, a file), for regeneration.
    var origin: String?
    var nodeTypes: [GraphNodeType]
    var linkTypes: [GraphLinkType]
    var nodes: [GraphNode]
    var links: [GraphLink]

    init(title: String, origin: String? = nil, nodeTypes: [GraphNodeType], linkTypes: [GraphLinkType],
         nodes: [GraphNode], links: [GraphLink]) {
        format = Self.format
        version = Self.currentVersion
        self.title = title
        self.origin = origin
        self.nodeTypes = nodeTypes
        self.linkTypes = linkTypes
        self.nodes = nodes
        self.links = links
    }

    private enum CodingKeys: String, CodingKey { case format, version, title, origin, nodeTypes, linkTypes, nodes, links }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        format = try container.decode(String.self, forKey: .format)
        guard format == Self.format else {
            throw GraphModelError.invalid("This file is not a GraphViewStudio graph (format “\(format)”).")
        }
        version = try container.decode(Int.self, forKey: .version)
        guard version == Self.currentVersion else {
            throw GraphModelError.invalid("Unsupported graph version \(version).")
        }
        title = try container.decode(String.self, forKey: .title)
        origin = try container.decodeIfPresent(String.self, forKey: .origin)
        nodeTypes = try container.decodeIfPresent([GraphNodeType].self, forKey: .nodeTypes) ?? []
        linkTypes = try container.decodeIfPresent([GraphLinkType].self, forKey: .linkTypes) ?? []
        nodes = try container.decode([GraphNode].self, forKey: .nodes)
        links = try container.decodeIfPresent([GraphLink].self, forKey: .links) ?? []
    }

    func nodeType(_ id: String) -> GraphNodeType? { nodeTypes.first { $0.id == id } }
    func linkType(_ id: String) -> GraphLinkType? { linkTypes.first { $0.id == id } }

    func validate() throws {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw GraphModelError.invalid("The graph needs a title.")
        }
        for (kind, ids) in [("node type", nodeTypes.map(\.id)), ("link type", linkTypes.map(\.id)), ("node", nodes.map(\.id))] {
            guard ids.allSatisfy({ !$0.isEmpty }), Set(ids).count == ids.count else {
                throw GraphModelError.invalid("Every \(kind) needs a unique, non-empty id.")
            }
        }
        for type in nodeTypes {
            guard type.colorHex.map({ GraphColor.isValid($0) }) ?? true else {
                throw GraphModelError.invalid("Node type “\(type.id)” has an invalid color; use #RRGGBB.")
            }
        }
        for type in linkTypes {
            guard type.colorHex.map({ GraphColor.isValid($0) }) ?? true else {
                throw GraphModelError.invalid("Link type “\(type.id)” has an invalid color; use #RRGGBB.")
            }
        }
        let nodeTypeIDs = Set(nodeTypes.map(\.id))
        for node in nodes {
            guard nodeTypeIDs.contains(node.type) else {
                throw GraphModelError.invalid("Node “\(node.id)” uses the undeclared type “\(node.type)”.")
            }
            guard !node.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  node.colorHex.map({ GraphColor.isValid($0) }) ?? true,
                  (node.x == nil) == (node.y == nil), node.x?.isFinite ?? true, node.y?.isFinite ?? true,
                  node.source?.line.map({ $0 > 0 }) ?? true else {
                throw GraphModelError.invalid("Node “\(node.id)” has an empty label, a bad color, line or position.")
            }
        }
        let nodeIDs = Set(nodes.map(\.id))
        let linkTypeIDs = Set(linkTypes.map(\.id))
        for link in links {
            guard nodeIDs.contains(link.from), nodeIDs.contains(link.to) else {
                throw GraphModelError.invalid("A link points at a node that does not exist (\(link.from) → \(link.to)).")
            }
            guard linkTypeIDs.contains(link.type) else {
                throw GraphModelError.invalid("A link uses the undeclared type “\(link.type)”.")
            }
        }
    }
}

enum GraphModelError: LocalizedError {
    case invalid(String)
    var errorDescription: String? {
        switch self { case let .invalid(message): message }
    }
}

enum GraphColor {
    static func isValid(_ hex: String) -> Bool {
        hex.utf8.count == 7 && hex.first == "#"
            && hex.dropFirst().utf8.allSatisfy { (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }
    }
}

/// The neutral graph's JSON form: pretty printed with sorted keys, so files diff well.
enum GraphJSON {
    static func encode(_ document: GraphDocument) throws -> Data {
        try document.validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(document)
    }

    static func decode(_ data: Data) throws -> GraphDocument {
        let document = try JSONDecoder().decode(GraphDocument.self, from: data)
        try document.validate()
        return document
    }

    /// Whether `data` is a neutral graph rather than a legacy project map.
    static func isGraph(_ data: Data) -> Bool {
        struct Header: Decodable { let format: String? }
        return (try? JSONDecoder().decode(Header.self, from: data))?.format == GraphDocument.format
    }
}
