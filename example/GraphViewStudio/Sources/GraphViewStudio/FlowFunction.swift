import Foundation

/// A function declaration identified by source facts that survive changes to line and column numbers.
struct FlowFunctionReference: Codable, Equatable, Hashable, Sendable {
    struct Signature: Codable, Equatable, Hashable, Sendable {
        let qualifiedName: String
        let inputs: [String]
        let output: String?

        var title: String {
            let parameters = inputs.joined(separator: ", ")
            return "\(qualifiedName)(\(parameters))" + (output.map { " → " + $0 } ?? "")
        }
    }

    let signature: Signature
    /// The source file of an assigned declaration. A reusable prefab instead matches the signature in its new map.
    let path: String?

    var portable: Self { Self(signature: signature, path: nil) }
}

/// Imported functions available to a planned call. Resolution requires one exact match; map IDs are display-only.
struct FlowFunctionCatalog: Equatable {
    struct Choice: Equatable {
        let id: String
        let reference: FlowFunctionReference
        let line: Int?

        var title: String { reference.signature.title }
        var location: String {
            (reference.path ?? "") + (line.map { ":\($0)" } ?? "")
        }
    }

    enum Resolution: Equatable {
        case available(Choice)
        case missing
        case ambiguous

        var choice: Choice? {
            if case .available(let choice) = self { return choice }
            return nil
        }
    }

    private let choices: [Choice]
    private let byReference: [FlowFunctionReference: [Choice]]

    var isEmpty: Bool { choices.isEmpty }

    init() {
        choices = []
        byReference = [:]
    }

    init(_ map: ProjectMap) {
        let byID = Dictionary(map.nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var parents: [String: Set<String>] = [:]
        for edge in map.edges where map.linkType(of: edge) == GraphBuiltins.contains.id {
            guard let parent = byID[edge.from], parent.kind != .file else { continue }
            parents[edge.to, default: []].insert(parent.id)
        }
        var choices: [Choice] = []
        var byReference: [FlowFunctionReference: [Choice]] = [:]
        for node in map.nodes where node.kind == .function && map.nodeType(of: node) == GraphBuiltins.function.id
            && !node.path.isEmpty {
            guard let name = Self.qualifiedName(of: node, parents: parents, nodes: byID) else { continue }
            let signature = FlowFunctionReference.Signature(qualifiedName: name, inputs: node.inputs.map(FunctionFlow.folded),
                                                            output: node.output.map(FunctionFlow.folded))
            let reference = FlowFunctionReference(signature: signature, path: node.path)
            let choice = Choice(id: node.id, reference: reference, line: node.line)
            choices.append(choice)
            byReference[reference, default: []].append(choice)
            byReference[reference.portable, default: []].append(choice)
        }
        self.choices = choices.sorted { a, b in
            let order = a.title.localizedStandardCompare(b.title)
            if order != .orderedSame { return order == .orderedAscending }
            return (a.reference.path ?? "", a.line ?? 0, a.id) < (b.reference.path ?? "", b.line ?? 0, b.id)
        }
        self.byReference = byReference
    }

    /// Walk the containment path with a visited set, leaving malformed or ambiguous paths out of the catalog.
    private static func qualifiedName(of node: ProjectMap.Node, parents: [String: Set<String>],
                                      nodes: [String: ProjectMap.Node]) -> String? {
        var names = [node.name]
        var current = node.id
        var visited: Set<String> = [current]
        while let owners = parents[current] {
            guard owners.count == 1, let id = owners.first, let parent = nodes[id], visited.insert(id).inserted else { return nil }
            names.append(parent.name.hasPrefix("extension ") ? String(parent.name.dropFirst("extension ".count)) : parent.name)
            current = id
        }
        return names.reversed().joined(separator: ".")
    }

    func matching(_ query: String) -> [Choice] {
        let terms = query.split(whereSeparator: \.isWhitespace).map { ExplorerSearchQuery(String($0)) }
        guard !terms.isEmpty else { return choices }
        return choices.filter { choice in terms.allSatisfy { $0.matches(choice.title) || $0.matches(choice.location) } }
    }

    func resolve(_ reference: FlowFunctionReference) -> Resolution {
        guard let matches = byReference[reference], let choice = matches.first else { return .missing }
        return matches.count == 1 ? .available(choice) : .ambiguous
    }
}
