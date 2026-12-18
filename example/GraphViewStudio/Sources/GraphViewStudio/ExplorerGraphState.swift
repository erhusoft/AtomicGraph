import Foundation
import AtomicGraph

struct ExplorerSearchResult: Equatable {
    let nodes: [CallMapNode]
    let matches: Set<String>
}

struct ExplorerInspector: Equatable {
    let node: CallMapNode?
    let callers: [CallMapNode]
    let callees: [CallMapNode]
    let projectNode: ProjectMap.Node?
    let functions: [ProjectMap.Node]
    let projectCallers: [ProjectMap.Node]
    let projectCallees: [ProjectMap.Node]
}

/// `localizedCaseInsensitiveContains` for one query against many texts. Bridging the locale for each call costs more
/// than the search itself, so plain ASCII texts and queries are compared byte by byte, which gives the same answer
/// whenever the current locale maps ASCII letters to ASCII letters (not in Turkish or Azerbaijani, where `I` lowers to
/// a dotless `ı`); anything else takes the localized search.
struct ExplorerSearchQuery {
    let query: String
    private let folded: [UInt8]
    private let asciiFast: Bool

    init(_ query: String) {
        self.query = query
        var folded: [UInt8] = []
        var ascii = true
        for byte in query.utf8 {
            if byte >= 0x80 { ascii = false; break }
            folded.append(Self.lower(byte))
        }
        self.folded = folded
        asciiFast = ascii && !folded.isEmpty && Self.localeMapsASCII
    }

    private static func lower(_ byte: UInt8) -> UInt8 { byte >= 65 && byte <= 90 ? byte + 32 : byte }

    private static var localeMapsASCII: Bool {
        let locale = Locale.current
        return "I".lowercased(with: locale) == "i" && "i".uppercased(with: locale) == "I"
    }

    func matches(_ text: String) -> Bool {
        guard asciiFast else { return text.localizedCaseInsensitiveContains(query) }
        let answer: Bool? = text.utf8.withContiguousStorageIfAvailable { bytes -> Bool? in
            // Every byte is checked to be ASCII before an answer is trusted: a later non-ASCII byte sends the text to
            // the localized search.
            for byte in bytes where byte >= 0x80 { return nil }
            let count = folded.count
            guard bytes.count >= count else { return false }
            let first = folded[0]
            var start = 0
            while start <= bytes.count - count {
                if Self.lower(bytes[start]) == first {
                    var offset = 1
                    while offset < count && Self.lower(bytes[start + offset]) == folded[offset] { offset += 1 }
                    if offset == count { return true }
                }
                start += 1
            }
            return false
        } ?? nil
        return answer ?? text.localizedCaseInsensitiveContains(query)
    }
}

private struct ExplorerSearchRule: Rule {
    let nodes: Attribute<[CallMapNode]>
    let query: Attribute<String>
    let counter: RuleEvaluationCounter

    var value: ExplorerSearchResult {
        counter.record("Explorer.Search")
        let nodes = nodes.value
        let query = query.value
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let search = ExplorerSearchQuery(q)
        var filtered: [CallMapNode] = []
        for node in nodes where q.isEmpty || search.matches(node.title) || search.matches(node.subtitle)
            || search.matches(node.moduleName) || search.matches(node.filePath) {
            filtered.append(node)
        }
        return ExplorerSearchResult(
            nodes: filtered,
            matches: q.isEmpty ? [] : Set(filtered.map(\.id))
        )
    }
}

private struct ExplorerInspectorRule: Rule {
    let nodes: Attribute<[CallMapNode]>
    let edges: Attribute<[CallMapEdge]>
    let selectedID: Attribute<String?>
    let project: Attribute<ProjectGraphDisplay?>
    let counter: RuleEvaluationCounter

    var value: ExplorerInspector {
        counter.record("Explorer.Inspector")
        let id = selectedID.value
        let nodes = nodes.value
        let edges = edges.value
        let display = project.value
        // Plain loops: one pass over each list, no closures (each would check the main actor on every call).
        var node: CallMapNode?
        if let id { for candidate in nodes where candidate.id == id { node = candidate; break } }
        var callerIDs = Set<String>(), calleeIDs = Set<String>()
        if let id {
            for edge in edges {
                if edge.to == id { callerIDs.insert(edge.from) }
                if edge.from == id { calleeIDs.insert(edge.to) }
            }
        }
        let projectNode = id.flatMap { display?.nodesByID[$0] }
        // What a node contains (a file's declarations, a type's members) and the call links, whatever their map kind.
        var functions: [ProjectMap.Node] = [], projectCallers: [ProjectMap.Node] = [], projectCallees: [ProjectMap.Node] = []
        if let id, let display {
            for edge in display.map.edges where edge.from == id || edge.to == id {
                let type = display.map.linkType(of: edge)
                if edge.from == id && type == GraphBuiltins.contains.id, let child = display.nodesByID[edge.to] { functions.append(child) }
                guard type == GraphBuiltins.calls.id else { continue }
                if edge.to == id, let caller = display.nodesByID[edge.from] { projectCallers.append(caller) }
                if edge.from == id, let callee = display.nodesByID[edge.to] { projectCallees.append(callee) }
            }
        }
        var callers: [CallMapNode] = [], callees: [CallMapNode] = []
        if !callerIDs.isEmpty || !calleeIDs.isEmpty {
            for candidate in nodes {
                if callerIDs.contains(candidate.id) { callers.append(candidate) }
                if calleeIDs.contains(candidate.id) { callees.append(candidate) }
            }
        }
        return ExplorerInspector(
            node: node,
            callers: callers,
            callees: callees,
            projectNode: projectNode,
            functions: functions,
            projectCallers: projectCallers,
            projectCallees: projectCallees
        )
    }
}

private struct ExplorerVisibilityRule: Rule {
    let modules: Attribute<[String]>
    let hiddenModules: Attribute<Set<String>>
    let counter: RuleEvaluationCounter

    var value: Set<String> {
        counter.record("Explorer.Visibility")
        return Set(modules.value).subtracting(hiddenModules.value)
    }
}

private struct ExplorerAdjacencyRule: Rule {
    let edges: Attribute<[CallMapEdge]>
    let counter: RuleEvaluationCounter

    var value: [String: [String]] {
        counter.record("Explorer.Adjacency")
        var adjacency: [String: [String]] = [:]
        for edge in edges.value {
            adjacency[edge.from, default: []].append(edge.to)
            adjacency[edge.to, default: []].append(edge.from)
        }
        return adjacency
    }
}

/// The rows of the cards in the Cards view, from the map alone: hiding a node type changes the edges shown, not them.
private struct ExplorerCardRowsRule: Rule {
    let project: Attribute<ProjectGraphDisplay?>

    var value: CardPortLayout { CardPortLayout(map: project.value?.map, edges: []) }
}

/// The rows of the cards in the Cards view and which of their anchors are wired, from the map and the edges shown.
private struct ExplorerCardPortsRule: Rule {
    let edges: Attribute<[CallMapEdge]>
    let rows: Attribute<CardPortLayout>
    let counter: RuleEvaluationCounter

    var value: CardPortLayout {
        counter.record("Explorer.CardPorts")
        let rows = rows.value
        return CardPortLayout(rows: rows.rows, addsPorts: rows.addsPorts, edges: edges.value)
    }
}

private struct ExplorerLocalScopeRule: Rule {
    let adjacency: Attribute<[String: [String]]>
    let selectedID: Attribute<String?>
    let enabled: Attribute<Bool>
    let depth: Attribute<Int>
    let counter: RuleEvaluationCounter

    var value: Set<String>? {
        counter.record("Explorer.LocalScope")
        guard enabled.value, let selected = selectedID.value else { return nil }
        let neighbors = adjacency.value
        let limit = depth.value
        var visited: Set<String> = [selected]
        var queue: [(String, Int)] = [(selected, 0)]
        var cursor = 0
        while cursor < queue.count {
            let (id, distance) = queue[cursor]
            cursor += 1
            guard distance < limit else { continue }
            for neighbor in neighbors[id, default: []] where visited.insert(neighbor).inserted {
                queue.append((neighbor, distance + 1))
            }
        }
        return visited
    }
}

@MainActor
final class ExplorerGraphState {
    let graph: Graph
    /// Re-evaluations per rule, for tests and the rule HUD.
    let ruleCounter = RuleEvaluationCounter()
    let subgraph: Subgraph
    private let nodes: Attribute<[CallMapNode]>
    private let edges: Attribute<[CallMapEdge]>
    private let modules: Attribute<[String]>
    private let project: Attribute<ProjectGraphDisplay?>
    private let query: Attribute<String>
    private let selectedID: Attribute<String?>
    /// The one record of which groups are hidden. The sidebar, the canvas, the graph options popover and the force
    /// graph's topology all read it; ``ForceGraphModel`` takes this same attribute (see ``ForceGraphModel/init(sharingGroupsWith:)``).
    let hiddenModulesAttribute: Attribute<Set<String>>
    private let localEnabled: Attribute<Bool>
    private let depth: Attribute<Int>
    private let searchAttribute: Attribute<ExplorerSearchResult>
    private let inspectorAttribute: Attribute<ExplorerInspector>
    private let visibilityAttribute: Attribute<Set<String>>
    private let localScopeAttribute: Attribute<Set<String>?>
    private let cardPortsAttribute: Attribute<CardPortLayout>

    init() {
        let graph = Graph()
        let subgraph = Subgraph(graph: graph)
        self.graph = graph
        self.subgraph = subgraph
        let counter = ruleCounter
        let attributes = subgraph.apply {
            let nodes = Attribute(value: [CallMapNode]())
            let edges = Attribute(value: [CallMapEdge]())
            let modules = Attribute(value: [String]())
            let project = Attribute(value: Optional<ProjectGraphDisplay>.none)
            let query = Attribute(value: "")
            let selectedID = Attribute(value: Optional<String>.none)
            let hiddenModules = Attribute(value: Set<String>())
            let localEnabled = Attribute(value: false)
            let depth = Attribute(value: 2)
            let adjacency = Attribute(ExplorerAdjacencyRule(edges: edges, counter: counter))
            return (nodes, edges, modules, project, query, selectedID, hiddenModules, localEnabled, depth,
                    Attribute(ExplorerSearchRule(nodes: nodes, query: query, counter: counter)),
                    Attribute(ExplorerInspectorRule(nodes: nodes, edges: edges, selectedID: selectedID, project: project, counter: counter)),
                    Attribute(ExplorerVisibilityRule(modules: modules, hiddenModules: hiddenModules, counter: counter)),
                    Attribute(ExplorerLocalScopeRule(adjacency: adjacency, selectedID: selectedID,
                                                     enabled: localEnabled, depth: depth, counter: counter)),
                    Attribute(ExplorerCardPortsRule(edges: edges, rows: Attribute(ExplorerCardRowsRule(project: project)),
                                                    counter: counter)))
        }
        (nodes, edges, modules, project, query, selectedID, hiddenModulesAttribute, localEnabled, depth,
         searchAttribute, inspectorAttribute, visibilityAttribute, localScopeAttribute, cardPortsAttribute) = attributes
    }

    func replaceGraph(nodes: [CallMapNode], edges: [CallMapEdge], modules: [String], project: ProjectGraphDisplay?) {
        self.nodes.value = nodes
        self.edges.value = edges
        self.modules.value = modules
        self.project.value = project
        selectedID.value = nil
        localEnabled.value = false
        if !hiddenModulesAttribute.value.isEmpty { hiddenModulesAttribute.value = [] }
    }

    func setQuery(_ value: String) { query.value = value }
    func select(_ id: String?) {
        selectedID.value = id
        localEnabled.value = id != nil
    }
    func setLocal(_ enabled: Bool) { localEnabled.value = enabled && selectedID.value != nil }
    func setDepth(_ value: Int) {
        precondition(value >= 1)
        depth.value = value
    }
    func setVisibleModules(_ value: Set<String>) { setHiddenModules(Set(modules.value).subtracting(value)) }
    func setHiddenModules(_ value: Set<String>) {
        if value != hiddenModulesAttribute.value { hiddenModulesAttribute.value = value }
    }
    var hiddenModules: Set<String> { hiddenModulesAttribute.value }

    var searchResult: ExplorerSearchResult { searchAttribute.value }
    var inspector: ExplorerInspector { inspectorAttribute.value }
    var visibleModules: Set<String> { visibilityAttribute.value }
    var isLocal: Bool { localEnabled.value }
    var localDepth: Int { depth.value }
    var localScope: Set<String>? { localScopeAttribute.value }
    var cardPorts: CardPortLayout { cardPortsAttribute.value }
}
