import AppKit
import AtomicGraph

/// Physics and appearance knobs exposed by the graph settings panel. Every value is normalized to `0...1`.
struct ForceGraphSettings: Equatable {
    var centerForce = 0.35
    var groupForce = 0.5
    var repelForce = 0.45
    var linkStrength = 0.5
    var linkDistance = 0.2
    var nodeSize = 0.45
    var lineThickness = 0.3
    /// Gives every group its own anchor around a circle, so clusters separate (groups mode).
    var separateGroups = false
}

/// What the graph shows, independent from the physics.
struct ForceGraphFilters: Equatable {
    var showFiles = true
    var showFunctions = true
    var showOrphans = true
    var showLabels = true
    var showArrows = false
    /// Space-separated terms that must all match: plain text, or `module:`, `kind:`, `path:`, `name:` fields.
    var query = ""
}

enum ForceGraphQuery {
    static func matches(_ node: CallMapNode, terms: [Substring]) -> Bool {
        for term in terms {
            let parts = term.split(separator: ":", maxSplits: 1)
            if parts.count == 2 {
                let value = String(parts[1])
                let field: String
                switch parts[0].lowercased() {
                case "module", "group", "tag": field = node.moduleName
                case "kind", "type": field = node.subtitle
                case "path", "file": field = node.filePath
                case "name", "title": field = node.title
                default: field = node.title + " " + node.moduleName + " " + node.filePath
                }
                if !value.isEmpty && !field.localizedCaseInsensitiveContains(value) { return false }
            } else if !(node.title.localizedCaseInsensitiveContains(term) || node.moduleName.localizedCaseInsensitiveContains(term)
                        || node.filePath.localizedCaseInsensitiveContains(term)) {
                return false
            }
        }
        return true
    }
}

struct ForceGraphLink: Equatable {
    let source: Int
    let target: Int
}

struct ForceGraphGroup: Equatable {
    let name: String
    let count: Int
    let colorIndex: Int
}

/// The visible part of the graph, as dense arrays that the simulation and the renderer index directly.
struct ForceGraphTopology: Equatable {
    var ids: [String] = []
    var titles: [String] = []
    var groupIndex: [Int] = []
    var colorOverrides: [NSColor?] = []
    var isFunction: [Bool] = []
    var links: [ForceGraphLink] = []
    var degree: [Int] = []
    var indexByID: [String: Int] = [:]
}

private struct ForceGraphGroupsRule: Rule {
    let nodes: Attribute<[CallMapNode]>
    let counter: RuleEvaluationCounter

    var value: [ForceGraphGroup] {
        counter.record("ForceGraph.Groups")
        var counts: [String: Int] = [:]
        for node in nodes.value { counts[node.moduleName, default: 0] += 1 }
        let ordered = counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        return ordered.enumerated().map { index, entry in
            ForceGraphGroup(name: entry.key, count: entry.value, colorIndex: index)
        }
    }
}

private struct ForceGraphTopologyRule: Rule {
    let nodes: Attribute<[CallMapNode]>
    let edges: Attribute<[CallMapEdge]>
    let filters: Attribute<ForceGraphFilters>
    let scope: Attribute<Set<String>?>
    let hiddenGroups: Attribute<Set<String>>
    let groups: Attribute<[ForceGraphGroup]>
    let counter: RuleEvaluationCounter

    var value: ForceGraphTopology {
        counter.record("ForceGraph.Topology")
        let filters = filters.value
        let scope = scope.value
        let hiddenGroups = hiddenGroups.value
        let groupIndex = Dictionary(uniqueKeysWithValues: groups.value.map { ($0.name, $0.colorIndex) })
        var candidates: [CallMapNode] = []
        let terms = filters.query.split(whereSeparator: \.isWhitespace).filter { $0.uppercased() != "AND" }
        for node in nodes.value {
            if !terms.isEmpty && !ForceGraphQuery.matches(node, terms: terms) { continue }
            let isFunction = node.subtitle == "Function"
            if isFunction ? !filters.showFunctions : !filters.showFiles { continue }
            if hiddenGroups.contains(node.moduleName) { continue }
            if let scope, !scope.contains(node.id) { continue }
            candidates.append(node)
        }
        var candidateIndex: [String: Int] = [:]
        for (index, node) in candidates.enumerated() where candidateIndex[node.id] == nil {
            candidateIndex[node.id] = index
        }
        var degree = [Int](repeating: 0, count: candidates.count)
        var pairs: [(Int, Int)] = []
        var seen = Set<Int>()
        for edge in edges.value {
            guard let source = candidateIndex[edge.from], let target = candidateIndex[edge.to], source != target else { continue }
            let low = min(source, target), high = max(source, target)
            guard seen.insert(low &* candidates.count &+ high).inserted else { continue }
            pairs.append((source, target))
            degree[source] += 1
            degree[target] += 1
        }
        var remap = [Int](repeating: -1, count: candidates.count)
        var topology = ForceGraphTopology()
        for (index, node) in candidates.enumerated() {
            if !filters.showOrphans && degree[index] == 0 { continue }
            if candidateIndex[node.id] != index { continue }
            remap[index] = topology.ids.count
            topology.indexByID[node.id] = topology.ids.count
            topology.ids.append(node.id)
            topology.titles.append(node.title)
            topology.groupIndex.append(groupIndex[node.moduleName] ?? 0)
            topology.colorOverrides.append(node.colorOverride)
            topology.isFunction.append(node.subtitle == "Function")
            topology.degree.append(degree[index])
        }
        topology.links = pairs.compactMap { source, target in
            let s = remap[source], t = remap[target]
            return s >= 0 && t >= 0 ? ForceGraphLink(source: s, target: t) : nil
        }
        return topology
    }
}

/// Picks the one setting the radii depend on, so moving a force slider stops here: the value is equal, and the
/// radii are not recomputed.
private struct ForceGraphNodeScaleRule: Rule {
    let settings: Attribute<ForceGraphSettings>
    let counter: RuleEvaluationCounter

    var value: Double {
        counter.record("ForceGraph.NodeScale")
        return 0.6 + settings.value.nodeSize * 2.2
    }
}

private struct ForceGraphRadiiRule: Rule {
    let topology: Attribute<ForceGraphTopology>
    let scale: Attribute<Double>
    let counter: RuleEvaluationCounter

    var value: [Double] {
        counter.record("ForceGraph.Radii")
        let topology = topology.value
        let scale = scale.value
        return topology.degree.indices.map { index in
            let base = topology.isFunction[index] ? 2.4 : 4.5
            return (base + Double(topology.degree[index]).squareRoot() * 1.9) * scale
        }
    }
}

private struct ForceGraphFocusRule: Rule {
    let topology: Attribute<ForceGraphTopology>
    let hoveredID: Attribute<String?>
    let selectedID: Attribute<String?>
    let counter: RuleEvaluationCounter

    var value: Set<String>? {
        counter.record("ForceGraph.Focus")
        guard let id = hoveredID.value ?? selectedID.value else { return nil }
        let topology = topology.value
        guard let index = topology.indexByID[id] else { return nil }
        var focus: Set<String> = [id]
        for link in topology.links {
            if link.source == index { focus.insert(topology.ids[link.target]) }
            if link.target == index { focus.insert(topology.ids[link.source]) }
        }
        return focus
    }
}

/// The reactive model behind the force graph: inputs and derived values live in an AtomicGraph graph, so changing a
/// slider only recomputes radii, hovering only recomputes the focus set, and filters rebuild the topology.
@MainActor
final class ForceGraphModel {
    let graph: Graph
    private let subgraph: Subgraph
    /// Re-evaluations per rule, for tests and the rule HUD.
    let ruleCounter = RuleEvaluationCounter()
    private let nodesInput: Attribute<[CallMapNode]>
    private let edgesInput: Attribute<[CallMapEdge]>
    private let filtersInput: Attribute<ForceGraphFilters>
    private let settingsInput: Attribute<ForceGraphSettings>
    private let scopeInput: Attribute<Set<String>?>
    private let hiddenGroupsInput: Attribute<Set<String>>
    private let hoveredInput: Attribute<String?>
    private let selectedInput: Attribute<String?>
    private let matchesInput: Attribute<Set<String>>
    private let groupsAttribute: Attribute<[ForceGraphGroup]>
    private let topologyAttribute: Attribute<ForceGraphTopology>
    private let radiiAttribute: Attribute<[Double]>
    private let focusAttribute: Attribute<Set<String>?>

    /// Hides the groups recorded in the explorer state, reading its attribute directly: both live in one graph.
    convenience init(sharingGroupsWith state: ExplorerGraphState) {
        self.init(graph: state.graph, hiddenGroups: state.hiddenModulesAttribute)
    }

    /// - Parameters:
    ///   - graph: the graph to build in; a new one by default.
    ///   - hiddenGroups: an attribute of `graph` that says which groups are hidden; a private input by default.
    init(graph: Graph = Graph(), hiddenGroups: Attribute<Set<String>>? = nil) {
        let subgraph = Subgraph(graph: graph)
        self.graph = graph
        self.subgraph = subgraph
        let counter = ruleCounter
        let attributes = subgraph.apply {
            let nodes = Attribute(value: [CallMapNode]())
            let edges = Attribute(value: [CallMapEdge]())
            let filters = Attribute(value: ForceGraphFilters())
            let settings = Attribute(value: ForceGraphSettings())
            let scope = Attribute(value: Optional<Set<String>>.none)
            let hidden = hiddenGroups ?? Attribute(value: Set<String>())
            let hovered = Attribute(value: Optional<String>.none)
            let selected = Attribute(value: Optional<String>.none)
            let matches = Attribute(value: Set<String>())
            let groups = Attribute(ForceGraphGroupsRule(nodes: nodes, counter: counter))
            let topology = Attribute(ForceGraphTopologyRule(nodes: nodes, edges: edges, filters: filters, scope: scope,
                                                            hiddenGroups: hidden, groups: groups, counter: counter))
            let scale = Attribute(ForceGraphNodeScaleRule(settings: settings, counter: counter))
            let radii = Attribute(ForceGraphRadiiRule(topology: topology, scale: scale, counter: counter))
            let focus = Attribute(ForceGraphFocusRule(topology: topology, hoveredID: hovered, selectedID: selected, counter: counter))
            return (nodes, edges, filters, settings, scope, hidden, hovered, selected, matches, groups, topology, radii, focus)
        }
        (nodesInput, edgesInput, filtersInput, settingsInput, scopeInput, hiddenGroupsInput, hoveredInput, selectedInput, matchesInput,
         groupsAttribute, topologyAttribute, radiiAttribute, focusAttribute) = attributes
    }

    func setGraph(nodes: [CallMapNode], edges: [CallMapEdge]) {
        nodesInput.value = nodes
        edgesInput.value = edges
        if let selected = selectedInput.value, !nodes.contains(where: { $0.id == selected }) { selectedInput.value = nil }
        hoveredInput.value = nil
    }

    var nodes: [CallMapNode] { nodesInput.value }

    var filters: ForceGraphFilters {
        get { filtersInput.value }
        set { if newValue != filtersInput.value { filtersInput.value = newValue } }
    }

    var settings: ForceGraphSettings {
        get { settingsInput.value }
        set { if newValue != settingsInput.value { settingsInput.value = newValue } }
    }

    var scope: Set<String>? {
        get { scopeInput.value }
        set { if newValue != scopeInput.value { scopeInput.value = newValue } }
    }

    /// Groups left out of the topology. When the model shares the explorer's attribute, writing here hides the group
    /// everywhere.
    var hiddenGroups: Set<String> {
        get { hiddenGroupsInput.value }
        set { if newValue != hiddenGroupsInput.value { hiddenGroupsInput.value = newValue } }
    }

    var hoveredID: String? {
        get { hoveredInput.value }
        set { if newValue != hoveredInput.value { hoveredInput.value = newValue } }
    }

    var selectedID: String? {
        get { selectedInput.value }
        set { if newValue != selectedInput.value { selectedInput.value = newValue } }
    }

    var searchMatches: Set<String> {
        get { matchesInput.value }
        set { if newValue != matchesInput.value { matchesInput.value = newValue } }
    }

    var groups: [ForceGraphGroup] { groupsAttribute.value }
    var topology: ForceGraphTopology { topologyAttribute.value }
    var radii: [Double] { radiiAttribute.value }
    var focus: Set<String>? { focusAttribute.value }
    var topologyBuildCount: Int { ruleCounter.count("ForceGraph.Topology") }
}

/// A d3-style velocity Verlet simulation: Barnes–Hut repulsion, springs on links and a centering pull.
/// The quadtree is built and walked with explicit stacks, so no step depends on the call stack.
@MainActor
final class ForceSimulation {
    private(set) var xs: [Double] = []
    private(set) var ys: [Double] = []
    private var vxs: [Double] = []
    private var vys: [Double] = []
    private var pinned: [Int: CGPoint] = [:]
    private(set) var alpha = 1.0
    var alphaTarget = 0.0
    let alphaMin = 0.001
    let alphaDecay = 1 - pow(0.001, 1.0 / 300)
    private(set) var lastTickDuration: TimeInterval = 0

    var isActive: Bool { alpha >= alphaMin || alphaTarget > 0 }
    var positions: [CGPoint] { zip(xs, ys).map { CGPoint(x: $0, y: $1) } }
    var count: Int { xs.count }

    func position(_ index: Int) -> CGPoint { CGPoint(x: xs[index], y: ys[index]) }

    func reset(topology: ForceGraphTopology, previous: [String: CGPoint]) {
        let count = topology.ids.count
        xs = .init(repeating: 0, count: count)
        ys = .init(repeating: 0, count: count)
        vxs = .init(repeating: 0, count: count)
        vys = .init(repeating: 0, count: count)
        pinned.removeAll()
        var placed = [Bool](repeating: false, count: count)
        for (index, id) in topology.ids.enumerated() {
            if let point = previous[id] {
                xs[index] = point.x
                ys[index] = point.y
                placed[index] = true
            }
        }
        let reused = placed.filter { $0 }.count
        // Place new nodes next to an already placed neighbor when there is one, else on a phyllotaxis spiral.
        var neighbors = [[Int]](repeating: [], count: count)
        for link in topology.links {
            neighbors[link.source].append(link.target)
            neighbors[link.target].append(link.source)
        }
        let golden = Double.pi * (3 - 5.0.squareRoot())
        var spiral = reused
        for index in 0..<count where !placed[index] {
            if reused > 0, let anchor = neighbors[index].first(where: { placed[$0] }) {
                let angle = Double(index) * golden
                xs[index] = xs[anchor] + cos(angle) * 18
                ys[index] = ys[anchor] + sin(angle) * 18
            } else {
                let radius = 14 * (0.5 + Double(spiral)).squareRoot()
                let angle = Double(spiral) * golden
                xs[index] = radius * cos(angle)
                ys[index] = radius * sin(angle)
                spiral += 1
            }
            placed[index] = true
        }
        alpha = reused == 0 ? 1 : (reused == count ? 0.12 : 0.5)
    }

    func reheat(_ value: Double = 0.5) { alpha = max(alpha, value) }

    /// Moves a node without pinning it (used to seed a layout).
    func place(_ index: Int, at point: CGPoint) {
        guard xs.indices.contains(index) else { return }
        xs[index] = point.x
        ys[index] = point.y
        vxs[index] = 0
        vys[index] = 0
    }

    func pin(_ index: Int, at point: CGPoint) {
        guard xs.indices.contains(index) else { return }
        pinned[index] = point
        xs[index] = point.x
        ys[index] = point.y
        vxs[index] = 0
        vys[index] = 0
    }

    func unpin(_ index: Int) {
        pinned[index] = nil
        reheat(0.3)
    }

    func tick(topology: ForceGraphTopology, settings: ForceGraphSettings) {
        let count = xs.count
        guard count > 0, topology.ids.count == count else { return }
        let start = CFAbsoluteTimeGetCurrent()
        alpha += (alphaTarget - alpha) * alphaDecay
        applyLinks(topology, settings)
        applyRepulsion(settings)
        applyGroupCohesion(topology, settings)
        let center = (0.01 + settings.centerForce * 0.09) * (settings.separateGroups ? 0.2 : 1)
        let decay = 0.6
        for index in 0..<count {
            vxs[index] -= xs[index] * center * alpha
            vys[index] -= ys[index] * center * alpha
            if let point = pinned[index] {
                xs[index] = point.x
                ys[index] = point.y
                vxs[index] = 0
                vys[index] = 0
                continue
            }
            vxs[index] *= decay
            vys[index] *= decay
            xs[index] += vxs[index]
            ys[index] += vys[index]
        }
        lastTickDuration = CFAbsoluteTimeGetCurrent() - start
    }

    private func applyLinks(_ topology: ForceGraphTopology, _ settings: ForceGraphSettings) {
        let distance = 24 + settings.linkDistance * 220
        let strengthScale = 0.15 + settings.linkStrength * 1.7
        for link in topology.links {
            let s = link.source, t = link.target
            let sourceDegree = Double(max(1, topology.degree[s])), targetDegree = Double(max(1, topology.degree[t]))
            var dx = xs[t] + vxs[t] - xs[s] - vxs[s]
            var dy = ys[t] + vys[t] - ys[s] - vys[s]
            if dx == 0 && dy == 0 { dx = 1e-3 * Double(s % 7 + 1); dy = 1e-3 * Double(t % 5 + 1) }
            let length = (dx * dx + dy * dy).squareRoot()
            var strength = min(1, strengthScale / min(sourceDegree, targetDegree))
            // When groups are separated, links across groups barely pull so each cluster can stand on its own.
            if settings.separateGroups && topology.groupIndex[s] != topology.groupIndex[t] { strength *= 0.02 }
            let factor = (length - distance) / length * alpha * strength
            dx *= factor
            dy *= factor
            let bias = sourceDegree / (sourceDegree + targetDegree)
            vxs[t] -= dx * bias
            vys[t] -= dy * bias
            vxs[s] += dx * (1 - bias)
            vys[s] += dy * (1 - bias)
        }
    }

    /// Pulls every node toward the centroid of its group, so modules gather into colored clusters.
    private func applyGroupCohesion(_ topology: ForceGraphTopology, _ settings: ForceGraphSettings) {
        let groups = (topology.groupIndex.max() ?? -1) + 1
        guard groups > 1 else { return }
        let strength = settings.groupForce * (settings.separateGroups ? 0.2 : 0.06)
        guard strength > 0 || settings.separateGroups else { return }
        var sumX = [Double](repeating: 0, count: groups)
        var sumY = [Double](repeating: 0, count: groups)
        var counts = [Double](repeating: 0, count: groups)
        for index in xs.indices {
            let group = topology.groupIndex[index]
            sumX[group] += xs[index]
            sumY[group] += ys[index]
            counts[group] += 1
        }
        for index in xs.indices {
            let group = topology.groupIndex[index]
            guard counts[group] > 1 else { continue }
            vxs[index] += (sumX[group] / counts[group] - xs[index]) * strength * alpha
            vys[index] += (sumY[group] / counts[group] - ys[index]) * strength * alpha
        }
        guard settings.separateGroups else { return }
        // Each group keeps its own shape and is moved as a whole towards a slot on a ring; slots are sized by the
        // group's expected footprint so big clusters get more room.
        let spread = 0.6 + settings.linkDistance
        let footprint = counts.map { $0 > 0 ? 22 * $0.squareRoot() * spread + 40 : 0 }
        let circumference = footprint.reduce(0, +) * 2 * 1.3
        let ring = max(footprint.max() ?? 0, circumference / (2 * .pi))
        let shift = (0.06 + settings.groupForce * 0.16) * alpha
        var angle = 0.0
        var offsetX = [Double](repeating: 0, count: groups)
        var offsetY = [Double](repeating: 0, count: groups)
        for group in 0..<groups where counts[group] > 0 {
            let share = footprint[group] * 2 * 1.3 / circumference * 2 * .pi
            let slot = angle + share / 2
            angle += share
            let radius = groups == 1 ? 0 : ring
            offsetX[group] = (cos(slot) * radius - sumX[group] / counts[group]) * shift
            offsetY[group] = (sin(slot) * radius - sumY[group] / counts[group]) * shift
        }
        for index in xs.indices {
            vxs[index] += offsetX[topology.groupIndex[index]]
            vys[index] += offsetY[topology.groupIndex[index]]
        }
    }

    // MARK: Barnes–Hut

    private var cellX: [Double] = []
    private var cellY: [Double] = []
    private var cellHalf: [Double] = []
    private var cellMass: [Double] = []
    private var cellComX: [Double] = []
    private var cellComY: [Double] = []
    private var cellBody: [Int] = []
    private var cellChild: [Int] = []
    private var cellParent: [Int] = []
    private var leafOf: [Int] = []

    private func makeCell(x: Double, y: Double, half: Double, parent: Int) -> Int {
        cellX.append(x); cellY.append(y); cellHalf.append(half)
        cellMass.append(0); cellComX.append(0); cellComY.append(0)
        cellBody.append(-1); cellParent.append(parent)
        cellChild.append(contentsOf: [-1, -1, -1, -1])
        return cellX.count - 1
    }

    private func quadrant(_ cell: Int, _ x: Double, _ y: Double) -> Int {
        (x >= cellX[cell] ? 1 : 0) + (y >= cellY[cell] ? 2 : 0)
    }

    private func child(_ cell: Int, _ quadrant: Int) -> Int {
        if cellChild[cell * 4 + quadrant] >= 0 { return cellChild[cell * 4 + quadrant] }
        let half = cellHalf[cell] / 2
        let created = makeCell(x: cellX[cell] + (quadrant & 1 == 1 ? half : -half),
                               y: cellY[cell] + (quadrant & 2 == 2 ? half : -half), half: half, parent: cell)
        cellChild[cell * 4 + quadrant] = created
        return created
    }

    private func buildTree() {
        let count = xs.count
        cellX.removeAll(keepingCapacity: true); cellY.removeAll(keepingCapacity: true)
        cellHalf.removeAll(keepingCapacity: true); cellMass.removeAll(keepingCapacity: true)
        cellComX.removeAll(keepingCapacity: true); cellComY.removeAll(keepingCapacity: true)
        cellBody.removeAll(keepingCapacity: true); cellChild.removeAll(keepingCapacity: true)
        cellParent.removeAll(keepingCapacity: true)
        var minX = Double.infinity, minY = Double.infinity, maxX = -Double.infinity, maxY = -Double.infinity
        for index in 0..<count {
            minX = min(minX, xs[index]); maxX = max(maxX, xs[index])
            minY = min(minY, ys[index]); maxY = max(maxY, ys[index])
        }
        let half = max(maxX - minX, maxY - minY) / 2 + 1
        _ = makeCell(x: (minX + maxX) / 2, y: (minY + maxY) / 2, half: half, parent: -1)
        let maxDepth = 48
        leafOf.removeAll(keepingCapacity: true)
        leafOf.append(contentsOf: repeatElement(0, count: count))
        for body in 0..<count {
            var cell = 0
            var depth = 0
            while true {
                let hasChildren = cellChild[cell * 4] >= 0 || cellChild[cell * 4 + 1] >= 0
                    || cellChild[cell * 4 + 2] >= 0 || cellChild[cell * 4 + 3] >= 0
                if hasChildren {
                    cell = child(cell, quadrant(cell, xs[body], ys[body]))
                    depth += 1
                    continue
                }
                if cellBody[cell] == -1 {
                    cellBody[cell] = body
                    leafOf[body] = cell
                    break
                }
                if depth >= maxDepth || cellBody[cell] == -2
                    || (xs[cellBody[cell]] == xs[body] && ys[cellBody[cell]] == ys[body]) {
                    // Coincident bodies share one aggregate leaf.
                    cellBody[cell] = -2
                    leafOf[body] = cell
                    break
                }
                let existing = cellBody[cell]
                cellBody[cell] = -1
                let moved = child(cell, quadrant(cell, xs[existing], ys[existing]))
                cellBody[moved] = existing
                leafOf[existing] = moved
            }
        }
        for body in 0..<count {
            let cell = leafOf[body]
            cellMass[cell] += 1
            cellComX[cell] += xs[body]
            cellComY[cell] += ys[body]
        }
        // Children are always created after their parents, so a reverse sweep accumulates bottom-up.
        for index in stride(from: cellX.count - 1, through: 1, by: -1) {
            let parent = cellParent[index]
            cellMass[parent] += cellMass[index]
            cellComX[parent] += cellComX[index]
            cellComY[parent] += cellComY[index]
        }
        for index in cellX.indices where cellMass[index] > 0 {
            cellComX[index] /= cellMass[index]
            cellComY[index] /= cellMass[index]
        }
    }

    /// Splits the repulsion between cores for large graphs; off only to compare with the one-thread result.
    var parallelRepulsion = true
    private var forceX: [Double] = []
    private var forceY: [Double] = []

    /// Every body's push from all others, through the quadtree. Each body's force is summed on its own and in the same
    /// order whatever the thread, so the result does not depend on how the bodies are split between cores.
    private func applyRepulsion(_ settings: ForceGraphSettings) {
        let count = xs.count
        guard count > 1 else { return }
        buildTree()
        if forceX.count != count {
            forceX = [Double](repeating: 0, count: count)
            forceY = [Double](repeating: 0, count: count)
        }
        let strength = -(18 + settings.repelForce * 420) * alpha
        xs.withUnsafeBufferPointer { xs in ys.withUnsafeBufferPointer { ys in
        cellComX.withUnsafeBufferPointer { comX in cellComY.withUnsafeBufferPointer { comY in
        cellMass.withUnsafeBufferPointer { mass in cellHalf.withUnsafeBufferPointer { half in
        cellBody.withUnsafeBufferPointer { body in cellChild.withUnsafeBufferPointer { child in
        forceX.withUnsafeMutableBufferPointer { fx in forceY.withUnsafeMutableBufferPointer { fy in
            let job = RepulsionJob(xs: xs.baseAddress!, ys: ys.baseAddress!, comX: comX.baseAddress!, comY: comY.baseAddress!,
                                   mass: mass.baseAddress!, half: half.baseAddress!, body: body.baseAddress!,
                                   child: child.baseAddress!, fx: fx.baseAddress!, fy: fy.baseAddress!,
                                   count: count, strength: strength)
            // Small graphs are not worth the threads.
            let chunks = !parallelRepulsion || count < 1_500 ? 1 : min(count / 256, ProcessInfo.processInfo.activeProcessorCount * 4)
            if chunks == 1 {
                job.run(chunk: 0, of: 1)
            } else {
                DispatchQueue.concurrentPerform(iterations: chunks) { @Sendable chunk in job.run(chunk: chunk, of: chunks) }
            }
        } }
        } }
        } }
        } }
        } }
        for index in 0..<count {
            vxs[index] += forceX[index]
            vys[index] += forceY[index]
        }
    }
}

/// The Barnes–Hut walk for a slice of the bodies, on raw buffers so worker threads can share the tree. Reads the
/// tree and positions; writes only its own bodies' forces.
private struct RepulsionJob: @unchecked Sendable {
    let xs, ys, comX, comY, mass, half: UnsafePointer<Double>
    let body, child: UnsafePointer<Int>
    let fx, fy: UnsafeMutablePointer<Double>
    let count: Int
    /// Already scaled by alpha.
    let strength: Double

    func run(chunk: Int, of chunks: Int) {
        let theta2 = 0.81
        let distanceMin2 = 1.0
        var stack: [Int] = []
        stack.reserveCapacity(512)
        for current in (count * chunk / chunks)..<(count * (chunk + 1) / chunks) {
            let x = xs[current], y = ys[current]
            var sumX = 0.0, sumY = 0.0
            stack.removeAll(keepingCapacity: true)
            stack.append(0)
            while let cell = stack.popLast() {
                let cellMass = mass[cell]
                if cellMass == 0 { continue }
                let cellBody = body[cell]
                if cellBody == current { continue }
                var dx = comX[cell] - x
                var dy = comY[cell] - y
                let width = half[cell] * 2
                var distance2 = dx * dx + dy * dy
                if cellBody >= 0 || cellBody == -2 || width * width / theta2 < distance2 {
                    if dx == 0 && dy == 0 {
                        dx = 1e-3 * Double(current % 11 + 1) - 6e-3
                        dy = 1e-3 * Double(current % 13 + 1) - 7e-3
                        distance2 = dx * dx + dy * dy
                    }
                    if distance2 < distanceMin2 { distance2 = (distanceMin2 * distance2).squareRoot() }
                    let w = strength * cellMass / distance2
                    sumX += dx * w
                    sumY += dy * w
                    continue
                }
                for quadrant in 0..<4 {
                    let next = child[cell * 4 + quadrant]
                    if next >= 0 { stack.append(next) }
                }
            }
            fx[current] = sumX
            fy[current] = sumY
        }
    }
}

