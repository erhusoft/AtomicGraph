import AppKit

/// One row of a node's card in the Cards view: a member, a parameter, the result or a port added by hand. Links can
/// leave from its right anchor and arrive at its left anchor.
struct CardPort: Equatable, Hashable, Sendable {
    /// Unique within its card; stored in a link's `sourcePort` or `targetPort`.
    let id: String
    let title: String
    let detail: String
}

/// Which end of a row an anchor is: links arrive on the left and leave from the right.
enum CardAnchorSide: Hashable, Sendable { case input, output }

/// A point links attach to: a row of a card, or the card's header when `port` is `nil`.
struct CardAnchor: Hashable, Sendable {
    let nodeID: String
    let port: String?
    let side: CardAnchorSide
}

/// The rows of every card and which anchors have links, read from the map and the edges on screen.
struct CardPortLayout: Equatable, Sendable {
    /// The node property that keeps ports added by hand.
    static let portsProperty = "ports"
    /// Rows past this many are summed up in one line, so a type with hundreds of members stays a card.
    static let maxRows = 12

    private(set) var rows: [String: [CardPort]] = [:]
    /// Nodes whose card offers a `+` button: nodes drawn by hand.
    private(set) var addsPorts: Set<String> = []
    private(set) var linkedAnchors: Set<CardAnchor> = []

    static func manualPortID(_ name: String) -> String { "port:" + name }

    init() {}

    init(rows: [String: [CardPort]], addsPorts: Set<String>, edges: [CallMapEdge]) {
        self.rows = rows
        self.addsPorts = addsPorts
        for edge in edges where edge.sourcePort != nil || edge.targetPort != nil {
            linkedAnchors.insert(CardAnchor(nodeID: edge.from, port: edge.sourcePort, side: .output))
            linkedAnchors.insert(CardAnchor(nodeID: edge.to, port: edge.targetPort, side: .input))
        }
    }

    func ports(of nodeID: String) -> [CardPort] { rows[nodeID] ?? [] }

    /// The rows drawn on a card, and how many more were left out.
    func shownPorts(of nodeID: String) -> (ports: ArraySlice<CardPort>, hidden: Int) {
        let all = ports(of: nodeID)
        return (all.prefix(Self.maxRows), max(0, all.count - Self.maxRows))
    }

    /// The row index of a port on its card, when it is drawn.
    func rowIndex(of port: String?, in nodeID: String) -> Int? {
        guard let port else { return nil }
        return shownPorts(of: nodeID).ports.firstIndex { $0.id == port }
    }

    /// Whether a wire may join two anchors: from a right anchor to a left anchor of another card, once.
    static func canConnect(_ source: CardAnchor, _ target: CardAnchor, existing: [CallMapEdge]) -> Bool {
        guard source.side == .output, target.side == .input, source.nodeID != target.nodeID else { return false }
        return !existing.contains {
            $0.from == source.nodeID && $0.to == target.nodeID && $0.sourcePort == source.port && $0.targetPort == target.port
        }
    }
}

/// Sizes and points of cards in world units (the canvas scales them by its zoom).
enum CardGeometry {
    static let width: CGFloat = 236
    static let headerHeight: CGFloat = 44
    static let rowHeight: CGFloat = 26
    static let addButtonHeight: CGFloat = 28
    static let bottomPadding: CGFloat = 8
    /// How close, in view points, the dragged wire must come to a left anchor to stick to it.
    static let snapRadius: CGFloat = 26

    /// Rows drawn, counting the “N more” line.
    static func rowCount(_ layout: CardPortLayout, _ nodeID: String) -> Int {
        let shown = layout.shownPorts(of: nodeID)
        return shown.ports.count + (shown.hidden > 0 ? 1 : 0)
    }

    static func size(rows: Int, addButton: Bool) -> NSSize {
        NSSize(width: width, height: headerHeight + CGFloat(rows) * rowHeight + (addButton ? addButtonHeight : 0) + bottomPadding)
    }

    static func size(of nodeID: String, in layout: CardPortLayout) -> NSSize {
        size(rows: rowCount(layout, nodeID), addButton: layout.addsPorts.contains(nodeID))
    }

    /// Where an anchor sits for a card whose top-left corner is `origin`: on a row's edge, or on the header's.
    static func anchorPoint(origin: NSPoint, row: Int?, side: CardAnchorSide) -> NSPoint {
        let x = side == .input ? origin.x : origin.x + width
        let y = row.map { origin.y + headerHeight + (CGFloat($0) + 0.5) * rowHeight } ?? origin.y + headerHeight / 2
        return NSPoint(x: x, y: y)
    }

    /// The rectangle of a row, in the same space as `origin`.
    static func rowRect(origin: NSPoint, row: Int) -> NSRect {
        NSRect(x: origin.x, y: origin.y + headerHeight + CGFloat(row) * rowHeight, width: width, height: rowHeight)
    }

    /// The `+` button below the rows.
    static func addButtonRect(origin: NSPoint, rows: Int) -> NSRect {
        NSRect(x: origin.x, y: origin.y + headerHeight + CGFloat(rows) * rowHeight, width: width, height: addButtonHeight)
    }

    /// The control points of a cubic Bézier that leaves `start` to the right and arrives at `end` from the left.
    /// `minimumReach` keeps the curve smooth when the ends are close or the target is behind the source.
    static func wireControls(from start: NSPoint, to end: NSPoint, minimumReach: CGFloat = 40) -> (NSPoint, NSPoint) {
        let reach = max(minimumReach, abs(end.x - start.x) * 0.5, abs(end.y - start.y) * 0.25)
        return (NSPoint(x: start.x + reach, y: start.y), NSPoint(x: end.x - reach, y: end.y))
    }

    /// The candidate nearest to `point` within `radius`, if any.
    static func snap<Key>(_ point: NSPoint, to candidates: [(key: Key, point: NSPoint)], radius: CGFloat) -> (key: Key, point: NSPoint)? {
        var best: (key: Key, point: NSPoint)?
        var bestDistance = radius
        for candidate in candidates {
            let distance = hypot(candidate.point.x - point.x, candidate.point.y - point.y)
            if distance <= bestDistance {
                bestDistance = distance
                best = candidate
            }
        }
        return best
    }
}

/// Reading a card's rows from the map.
extension CardPortLayout {
    init(map: ProjectMap?, edges: [CallMapEdge]) {
        var rows: [String: [CardPort]] = [:]
        var addsPorts: Set<String> = []
        if let map {
            let types = Dictionary(map.resolvedNodeTypes.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            let byID = Dictionary(map.nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var members: [String: [ProjectMap.Node]] = [:]
            for edge in map.edges where map.linkType(of: edge) == GraphBuiltins.contains.id {
                if let child = byID[edge.to] { members[edge.from, default: []].append(child) }
            }
            for node in map.nodes {
                var ports: [CardPort] = []
                let children = (members[node.id] ?? []).sorted { ($0.line ?? 0, $0.name) < ($1.line ?? 0, $1.name) }
                if node.kind != .file {
                    for child in children {
                        ports.append(CardPort(id: child.id, title: child.name, detail: types[map.nodeType(of: child)] ?? ""))
                    }
                }
                if children.isEmpty || node.kind == .file {
                    for (index, input) in node.inputs.enumerated() {
                        ports.append(CardPort(id: "input:\(index)", title: input, detail: "input"))
                    }
                    if let output = node.output { ports.append(CardPort(id: "output", title: output, detail: "output")) }
                }
                for name in node.properties?[Self.portsProperty] ?? [] {
                    ports.append(CardPort(id: Self.manualPortID(name), title: name, detail: ""))
                }
                if !ports.isEmpty { rows[node.id] = ports }
                if node.kind == .custom && node.path.isEmpty { addsPorts.insert(node.id) }
            }
        }
        self.init(rows: rows, addsPorts: addsPorts, edges: edges)
    }
}
