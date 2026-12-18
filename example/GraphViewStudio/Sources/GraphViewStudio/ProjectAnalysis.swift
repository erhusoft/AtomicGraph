import Foundation

/// Everything the Swift generator finds in a project, before anything is left out: the full graph (every declaration
/// and every relation, exactly what ``SwiftCodeGraphSource`` produces) with how many nodes there are of each kind and
/// in each module, and how many links of each relation.
///
/// The analysis parses once. A ``MapSelection`` applied to it only filters what was already found, so the user can
/// change what to map as often as they like without the sources being read again.
struct ProjectAnalysis: Sendable {
    /// One row of the analysis: a kind, a module or a relation, with how many nodes or links it has.
    struct Entry: Equatable, Sendable {
        let id: String
        let name: String
        let count: Int
    }

    /// The unfiltered graph.
    let document: GraphDocument
    /// The folder the sources were read from, when they came from one.
    var sourceDirectory: String?
    /// Nodes per node type (`file`, `struct`, `function`, `external`…), in the graph's type order.
    let kinds: [Entry]
    /// Files and declarations per module (the first folder below the project's sources, `Root` for files directly in
    /// it), by name. Types from outside the project belong to no module.
    let modules: [Entry]
    /// Links per relation (``relation(of:)``), in the graph's link type order.
    let relations: [Entry]
    /// Where the calls of ``document`` come from; `nil` when the compiler was not asked (the analysis the studio
    /// always made).
    var callResolution: CallResolution?
    /// The same project with calls estimated from syntax, when ``document``'s come from the compiler.
    private var syntacticAlternative: AnalysisBox?

    /// Each node's module; `nil` for nodes without a source file.
    private let nodeModules: [String?]
    /// Each link's relation.
    private let linkRelations: [String]
    /// Each link's ends, as node indices.
    private let linkEnds: [(from: Int, to: Int)]

    init(document: GraphDocument, sourceDirectory: String? = nil) {
        self.document = document
        self.sourceDirectory = sourceDirectory
        var index: [String: Int] = [:]
        index.reserveCapacity(document.nodes.count)
        var kindCounts: [String: Int] = [:]
        var moduleCounts: [String: Int] = [:]
        var nodeModules: [String?] = []
        nodeModules.reserveCapacity(document.nodes.count)
        for (position, node) in document.nodes.enumerated() {
            index[node.id] = position
            kindCounts[node.type, default: 0] += 1
            let module = node.source.map { ProjectMap.moduleName(forPath: $0.path) }
            nodeModules.append(module)
            if let module { moduleCounts[module, default: 0] += 1 }
        }
        var relationCounts: [String: Int] = [:]
        var linkRelations: [String] = []
        var linkEnds: [(from: Int, to: Int)] = []
        linkRelations.reserveCapacity(document.links.count)
        linkEnds.reserveCapacity(document.links.count)
        for link in document.links {
            let relation = Self.relation(of: link)
            relationCounts[relation, default: 0] += 1
            linkRelations.append(relation)
            // `GraphDocument.validate()` guarantees both ends exist.
            linkEnds.append((index[link.from] ?? 0, index[link.to] ?? 0))
        }
        self.nodeModules = nodeModules
        self.linkRelations = linkRelations
        self.linkEnds = linkEnds
        kinds = document.nodeTypes.compactMap { type in kindCounts[type.id].map { Entry(id: type.id, name: type.name, count: $0) } }
        modules = moduleCounts.keys.sorted().map { Entry(id: $0, name: $0, count: moduleCounts[$0]!) }
        var relations: [Entry] = []
        for type in document.linkTypes {
            if type.id == GraphBuiltins.calls.id {
                if let count = relationCounts[type.id] { relations.append(Entry(id: type.id, name: type.name, count: count)) }
                if let count = relationCounts[MapSelection.possibleCalls] {
                    relations.append(Entry(id: MapSelection.possibleCalls, name: "Possible calls", count: count))
                }
            } else if let count = relationCounts[type.id] {
                relations.append(Entry(id: type.id, name: type.name, count: count))
            }
        }
        self.relations = relations
    }

    /// The analysis with calls estimated from syntax: itself unless its calls come from the compiler.
    func withSyntacticCalls() -> ProjectAnalysis {
        guard var alternative = syntacticAlternative?.analysis else { return self }
        alternative.sourceDirectory = sourceDirectory
        return alternative
    }

    /// Reads and resolves Swift sources (keyed by `Sources/<project>/<relative path>`).
    static func analyze(sources: [String: String], project: String) throws -> ProjectAnalysis {
        ProjectAnalysis(document: try SwiftCodeGraphSource.document(sources: sources, project: project))
    }

    /// The same, parsing only the files whose text changed since `cache` last saw them.
    static func analyze(sources: [String: String], project: String, cache: inout SwiftScanCache) throws -> ProjectAnalysis {
        ProjectAnalysis(document: try SwiftCodeGraphSource.document(sources: sources, project: project, cache: &cache))
    }

    /// Reads and resolves Swift sources read from `request.sourceDirectory`, with the calls `provider` gives
    /// (``CallIndexProvider``) in place of the syntactic estimate. Without a provider this is the plain analysis.
    /// When the provider cannot help (no package, the build fails or is skipped, no toolchain), the calls are
    /// estimated from syntax and ``callResolution`` says why; only syntax errors in the sources throw.
    static func analyze(sources: [String: String], project: String, cache: inout SwiftScanCache,
                        verifyingCallsWith provider: CallIndexProvider?, request: CallIndexRequest) throws -> ProjectAnalysis {
        let scanned = try SwiftCodeGraphSource.scan(sources: sources, cache: &cache)
        let syntactic = try SwiftCodeGraphSource.document(scanned: scanned, project: project).document
        guard let provider else { return ProjectAnalysis(document: syntactic) }
        func estimated(_ note: String) -> ProjectAnalysis {
            var analysis = ProjectAnalysis(document: syntactic)
            analysis.callResolution = CallResolution(source: .syntax, note: note)
            return analysis
        }
        let index: CompilerCallIndex
        do {
            index = try provider.callIndex(for: request).relativized(toSourceDirectory: request.sourceDirectory.path, project: project)
        } catch is CancellationError {
            return estimated("the compiler step was skipped")
        } catch let unavailable as CallIndexUnavailable {
            return estimated(unavailable.reason)
        } catch {
            return estimated("the index could not be read")
        }
        let mapped = try SwiftCodeGraphSource.document(scanned: scanned, project: project, calls: index)
        let fallback = mapped.fallbackFiles.count
        guard fallback < scanned.count else { return estimated("the index covers none of the files") }
        var analysis = ProjectAnalysis(document: mapped.document)
        analysis.callResolution = CallResolution(
            source: .compiler, note: fallback == 0 ? nil : "\(fallback) file\(fallback == 1 ? "" : "s") estimated from syntax")
        analysis.syntacticAlternative = AnalysisBox(estimated("compiler verification turned off"))
        return analysis
    }

    /// The relation a link stands for: its link type, except that a call that may mean several declarations (a
    /// `possible call`) is told apart from a certain one.
    static func relation(of link: GraphLink) -> String {
        link.type == GraphBuiltins.calls.id && (link.label ?? GraphBuiltins.callLabel) == GraphBuiltins.callLabel
            ? MapSelection.possibleCalls : link.type
    }

    // MARK: Applying a selection

    /// How many nodes and links the map built with `selection` has.
    func totals(for selection: MapSelection) -> (nodes: Int, links: Int) {
        let kept = mask(for: selection)
        return (kept.nodes.reduce(0) { $1 ? $0 + 1 : $0 }, kept.links.reduce(0) { $1 ? $0 + 1 : $0 })
    }

    /// The graph with what `selection` leaves out removed.
    ///
    /// The rule, so that no link is left dangling and none is re-pointed:
    /// - A node stays when its kind is selected and, if it comes from a file, that file's module is selected.
    /// - A link stays when its relation is selected and both of its ends stay. Nothing is re-pointed: a call between
    ///   two functions stays when their files are left out, but when a type is left out, the `contains` links from
    ///   it to its members go, and the members are not given to the file instead (the map does not claim a
    ///   containment the source does not write). Likewise an extension of a left-out type loses its `extends` link.
    /// - A node without a source file (a type from outside the project, such as `Equatable`) stays only while a link
    ///   that stays still reaches it.
    ///
    /// Only the node and link types the remaining graph uses are declared.
    /// - Throws: when the selection leaves no node.
    func document(for selection: MapSelection) throws -> GraphDocument {
        let kept = mask(for: selection)
        var nodes: [GraphNode] = []
        for (index, node) in document.nodes.enumerated() where kept.nodes[index] { nodes.append(node) }
        guard !nodes.isEmpty else {
            throw GraphModelError.invalid("The selection leaves nothing to map. Include at least one kind of declaration in a selected module.")
        }
        var links: [GraphLink] = []
        for (index, link) in document.links.enumerated() where kept.links[index] { links.append(link) }
        let usedNodeTypes = Set(nodes.map(\.type))
        let usedLinkTypes = Set(links.map(\.type))
        let filtered = GraphDocument(
            title: document.title, origin: document.origin,
            nodeTypes: document.nodeTypes.filter { usedNodeTypes.contains($0.id) },
            linkTypes: document.linkTypes.filter { usedLinkTypes.contains($0.id) }, nodes: nodes, links: links)
        try filtered.validate()
        return filtered
    }

    private func mask(for selection: MapSelection) -> (nodes: [Bool], links: [Bool]) {
        var nodes = document.nodes.indices.map { index in
            selection.includesKind(document.nodes[index].type) && (nodeModules[index].map(selection.includesModule) ?? true)
        }
        var links = linkRelations.indices.map { index in
            selection.includesRelation(linkRelations[index]) && nodes[linkEnds[index].from] && nodes[linkEnds[index].to]
        }
        // Nodes without a source only make sense through the links that reach them.
        var reached = [Bool](repeating: false, count: nodes.count)
        for index in links.indices where links[index] {
            reached[linkEnds[index].from] = true
            reached[linkEnds[index].to] = true
        }
        for index in nodes.indices where nodes[index] && nodeModules[index] == nil && !reached[index] { nodes[index] = false }
        // A pruned node had no kept link, so `links` needs no second pass; keep the invariant explicit anyway.
        for index in links.indices where links[index] && !(nodes[linkEnds[index].from] && nodes[linkEnds[index].to]) {
            links[index] = false
        }
        return (nodes, links)
    }
}

/// Holds an analysis inside another (a struct cannot contain itself).
private final class AnalysisBox: Sendable {
    let analysis: ProjectAnalysis
    init(_ analysis: ProjectAnalysis) { self.analysis = analysis }
}

/// What to leave out of a generated map: kinds of node (by node type id), modules and relations
/// (``ProjectAnalysis/relation(of:)``). It lists what is excluded, so kinds, modules or relations a project gains
/// later are included by default; the default, ``everything``, is the map the generator has always made.
struct MapSelection: Codable, Equatable, Sendable {
    /// The relation of a call that may mean several declarations.
    static let possibleCalls = "possibleCalls"
    static let everything = MapSelection()

    var excludedKinds: Set<String> = []
    var excludedModules: Set<String> = []
    var excludedRelations: Set<String> = []

    init(excludedKinds: Set<String> = [], excludedModules: Set<String> = [], excludedRelations: Set<String> = []) {
        self.excludedKinds = excludedKinds
        self.excludedModules = excludedModules
        self.excludedRelations = excludedRelations
    }

    var includesEverything: Bool { excludedKinds.isEmpty && excludedModules.isEmpty && excludedRelations.isEmpty }

    func includesKind(_ id: String) -> Bool { !excludedKinds.contains(id) }
    func includesModule(_ name: String) -> Bool { !excludedModules.contains(name) }
    func includesRelation(_ id: String) -> Bool { !excludedRelations.contains(id) }

    mutating func setKind(_ id: String, included: Bool) { Self.set(&excludedKinds, id, included) }
    mutating func setModule(_ name: String, included: Bool) { Self.set(&excludedModules, name, included) }
    mutating func setRelation(_ id: String, included: Bool) { Self.set(&excludedRelations, id, included) }

    private static func set(_ excluded: inout Set<String>, _ id: String, _ included: Bool) {
        if included { excluded.remove(id) } else { excluded.insert(id) }
    }

    private enum CodingKeys: String, CodingKey { case excludedKinds, excludedModules, excludedRelations }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        excludedKinds = try container.decodeIfPresent(Set<String>.self, forKey: .excludedKinds) ?? []
        excludedModules = try container.decodeIfPresent(Set<String>.self, forKey: .excludedModules) ?? []
        excludedRelations = try container.decodeIfPresent(Set<String>.self, forKey: .excludedRelations) ?? []
    }

    /// Sorted, so a saved map does not change from one save to the next.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(excludedKinds.sorted(), forKey: .excludedKinds)
        try container.encode(excludedModules.sorted(), forKey: .excludedModules)
        try container.encode(excludedRelations.sorted(), forKey: .excludedRelations)
    }
}

/// The last selection made for each project, kept in user defaults by the project's source folder.
struct MapSelectionStore {
    static let keyPrefix = "GraphViewStudio.mapSelection:"
    let preferences: UserDefaults

    func selection(forProjectAt path: String) -> MapSelection {
        guard let data = preferences.data(forKey: Self.keyPrefix + path),
              let selection = try? JSONDecoder().decode(MapSelection.self, from: data) else { return .everything }
        return selection
    }

    func remember(_ selection: MapSelection, forProjectAt path: String) {
        if selection.includesEverything {
            preferences.removeObject(forKey: Self.keyPrefix + path)
        } else if let data = try? JSONEncoder().encode(selection) {
            preferences.set(data, forKey: Self.keyPrefix + path)
        }
    }
}
