import Foundation
import SwiftParser
import SwiftSyntax

/// Something that produces a neutral graph: Swift code, a JSON file, a folder of Markdown notes.
protocol GraphSource {
    var displayName: String { get }
    func load() throws -> GraphDocument
}

/// The types the studio knows without a declaration; a map that does not declare types uses these.
enum GraphBuiltins {
    static let file = GraphNodeType(id: "file", name: "File")
    static let function = GraphNodeType(id: "function", name: "Function")
    static let node = GraphNodeType(id: "node", name: "Node")
    static let contains = GraphLinkType(id: "contains", name: "Contains")
    static let calls = GraphLinkType(id: "calls", name: "Calls")
    static let connection = GraphLinkType(id: "connection", name: "Connection")

    static let nodeTypes = [file, function, node]
    static let linkTypes = [contains, calls, connection]
    /// The label a `calls` link has when the source gives none.
    static let callLabel = "possible call"
    /// A call with exactly one possible target.
    static let certainCallLabel = "call"
}

// MARK: - Swift code

/// Reads Swift files with swift-syntax: files and functions become nodes, a file contains its functions, and a call
/// by name links a function to every function with that name (a candidate, not a resolved call).
struct SwiftCodeGraphSource: GraphSource {
    let directory: URL
    var project: String?

    var displayName: String { project ?? directory.lastPathComponent }

    func load() throws -> GraphDocument {
        let root = directory.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw GraphModelError.invalid("The selected source folder does not exist.")
        }
        let name = project ?? root.lastPathComponent
        var document = try Self.document(sources: Self.readSources(in: root, project: name), project: name)
        document.origin = root.path
        return document
    }

    /// Every `.swift` file below `root`, keyed by `Sources/<project>/<relative path>`.
    static func readSources(in root: URL, project: String) throws -> [String: String] {
        var enumerationError: Error?
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles],
            errorHandler: { _, error in enumerationError = error; return false }
        ) else {
            throw GraphModelError.invalid("Cannot enumerate the selected source folder.")
        }
        var sources: [String: String] = [:]
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            let relative = "Sources/\(project)/" + String(url.standardizedFileURL.path.dropFirst(root.path.count + 1))
            sources[relative] = try String(contentsOf: url, encoding: .utf8)
        }
        if let enumerationError { throw enumerationError }
        guard !sources.isEmpty else { throw GraphModelError.invalid("No Swift source files found.") }
        return sources
    }

    /// The node type of each kind of declaration, in the order types are declared.
    static let declarationTypes: [SwiftDeclaration.Kind: GraphNodeType] = [
        .struct: GraphNodeType(id: "struct", name: "Struct", shape: .square, symbol: "s.square"),
        .class: GraphNodeType(id: "class", name: "Class", shape: .square, symbol: "c.square"),
        .enum: GraphNodeType(id: "enum", name: "Enum", shape: .square, symbol: "e.square"),
        .protocol: GraphNodeType(id: "protocol", name: "Protocol", shape: .diamond, symbol: "p.square"),
        .actor: GraphNodeType(id: "actor", name: "Actor", shape: .square, symbol: "a.square"),
        .extension: GraphNodeType(id: "extension", name: "Extension", shape: .hexagon, symbol: "puzzlepiece.extension"),
        .typealias: GraphNodeType(id: "typealias", name: "Type Alias", shape: .square, symbol: "equal.square"),
        .associatedtype: GraphNodeType(id: "associatedtype", name: "Associated Type", shape: .square, symbol: "t.square"),
        .function: GraphBuiltins.function,
        .initializer: GraphNodeType(id: "initializer", name: "Initializer", symbol: "hammer"),
        .deinit: GraphNodeType(id: "deinit", name: "Deinitializer", symbol: "trash"),
        .subscript: GraphNodeType(id: "subscript", name: "Subscript", symbol: "curlybraces"),
        .property: GraphNodeType(id: "property", name: "Property", shape: .triangle, symbol: "p.circle"),
        .case: GraphNodeType(id: "case", name: "Case", shape: .triangle, symbol: "list.bullet"),
        .event: GraphNodeType(id: "event", name: "UI Event", shape: .diamond, symbol: "hand.tap"),
    ]
    static let typeOrder: [SwiftDeclaration.Kind] = [
        .struct, .class, .enum, .protocol, .actor, .extension, .typealias, .associatedtype,
        .function, .initializer, .deinit, .subscript, .property, .case, .event,
    ]
    static let extends = GraphLinkType(id: "extends", name: "Extends", dashed: true)
    static let conforms = GraphLinkType(id: "conforms", name: "Conforms", colorHex: "#64D2FF", dashed: true)
    static let inherits = GraphLinkType(id: "inherits", name: "Inherits", colorHex: "#FF9F0A")
    /// A type from outside the project that a project type conforms to or inherits from.
    static let externalType = GraphNodeType(id: "external", name: "External Type", shape: .circle, symbol: "shippingbox")
    /// Declarations that make calls.
    private static let callers: Set<SwiftDeclaration.Kind> = [.function, .initializer, .deinit, .subscript, .event]

    /// Every declaration becomes a node of its kind's type. A file contains its top-level declarations, a type or
    /// extension its members, a function its local declarations; an extension extends the project type it names; a
    /// function, initializer, deinitializer or subscript calls every function with the called name.
    static func document(sources: [String: String], project: String) throws -> GraphDocument {
        var cache = SwiftScanCache()
        return try document(sources: sources, project: project, cache: &cache)
    }

    /// The same, parsing only the files whose text changed since `cache` last saw them.
    static func document(sources: [String: String], project: String, cache: inout SwiftScanCache) throws -> GraphDocument {
        try document(scanned: scan(sources: sources, cache: &cache), project: project).document
    }

    /// The same, with the calls the compiler resolved (``CompilerCallIndex``, with map paths) instead of the
    /// syntactic estimate, for every file the index covers. A file stays with the syntax when the index does not
    /// cover it or names a caller in it that no declaration of the scanner matches; those files are returned.
    static func mappedDocument(sources: [String: String], project: String, cache: inout SwiftScanCache,
                               calls: CompilerCallIndex?) throws -> (document: GraphDocument, fallbackFiles: [String]) {
        try document(scanned: scan(sources: sources, cache: &cache), project: project, calls: calls)
    }

    /// Each file's declarations, parsing only the files whose text changed since `cache` last saw them.
    static func scan(sources: [String: String], cache: inout SwiftScanCache) throws -> [String: [SwiftDeclaration]] {
        var scanned: [String: [SwiftDeclaration]] = [:]
        var run = SwiftScanCache.Run(parsed: 0, reused: 0)
        for path in sources.keys.sorted() {
            guard let source = sources[path] else { continue }
            if let entry = cache.entries[path], entry.source == source {
                scanned[path] = entry.declarations
                run.reused += 1
                continue
            }
            let tree = Parser.parse(source: source)
            guard !tree.hasError else {
                throw GraphModelError.invalid("Syntax errors in \(path); the map was not generated.")
            }
            scanned[path] = SwiftDeclarationScanner.scan(tree: tree, path: path)
            run.parsed += 1
        }
        cache.entries = cache.entries.filter { sources[$0.key] != nil }
        for (path, declarations) in scanned { cache.entries[path] = .init(source: sources[path]!, declarations: declarations) }
        cache.lastRun = run
        return scanned
    }

    static func document(scanned: [String: [SwiftDeclaration]], project: String,
                         calls index: CompilerCallIndex? = nil) throws -> (document: GraphDocument, fallbackFiles: [String]) {
        var nodes: [GraphNode] = []
        var links = Set<GraphLink>()
        var files: [[SwiftDeclaration]] = []
        /// Each declaration's node index, in the order the resolver numbers them.
        var nodeIndices: [Int] = []
        var extensions: [(id: String, type: String)] = []
        var typeIDs: [String: String] = [:]
        for path in scanned.keys.sorted() {
            guard let declarations = scanned[path] else { continue }
            let fileID = "file:\(path)"
            nodes.append(GraphNode(id: fileID, label: URL(fileURLWithPath: path).lastPathComponent, type: "file",
                                   source: GraphSourceLocation(path: path)))
            let ids = declarations.map { declaration -> String in
                let base = "\(declaration.kind == .function ? "function" : declaration.kind.rawValue):\(path):\(declaration.line):\(declaration.column)"
                return declaration.kind == .property || declaration.kind == .case ? "\(base):\(declaration.name)" : base
            }
            for (index, declaration) in declarations.enumerated() {
                guard let type = declarationTypes[declaration.kind] else { continue }
                var properties: [String: [String]] = [:]
                if !declaration.inputs.isEmpty { properties["inputs"] = declaration.inputs }
                if let output = declaration.output { properties["output"] = [output] }
                if !declaration.inherited.isEmpty { properties["inherits"] = declaration.inherited }
                if let event = declaration.uiEvent { properties["ui"] = [event] }
                let label = switch declaration.kind {
                case .function: declaration.baseName
                case .extension: "extension \(declaration.name)"
                default: declaration.name
                }
                let id = ids[index]
                nodeIndices.append(nodes.count)
                nodes.append(GraphNode(id: id, label: label, type: type.id, summary: declaration.documentation,
                                       source: GraphSourceLocation(path: path, line: declaration.line), properties: properties))
                links.insert(GraphLink(from: declaration.parent.map { ids[$0] } ?? fileID, to: id, type: "contains"))
                if declaration.kind == .extension {
                    extensions.append((id, declaration.name))
                } else if [.struct, .class, .enum, .protocol, .actor].contains(declaration.kind), !declaration.isLocal,
                          typeIDs[declaration.qualifiedName] == nil {
                    typeIDs[declaration.qualifiedName] = id
                }
            }
            files.append(declarations)
        }
        let resolver = SwiftCallResolver(files: files)
        for (id, type) in extensions {
            if let target = typeIDs[type] { links.insert(GraphLink(from: id, to: target, type: extends.id)) }
        }
        // Conformance and inheritance go from the type (an extension's, when it extends a project type) to the
        // project type or to a node for the type from elsewhere.
        var externalIDs = Set<String>()
        for relation in resolver.relations() {
            let from = typeIDs[relation.source] ?? nodes[nodeIndices[relation.declaration]].id
            let to: String
            if relation.isProjectType, let id = typeIDs[relation.target] {
                to = id
            } else {
                to = "external:\(relation.target)"
                if externalIDs.insert(to).inserted {
                    nodes.append(GraphNode(id: to, label: relation.target, type: externalType.id))
                }
            }
            links.insert(GraphLink(from: from, to: to, type: relation.kind == .inherits ? inherits.id : conforms.id))
        }
        // A call with one possible target (``SwiftCallResolver/isCertain(_:)``) is a `call`; one that stays ambiguous
        // links to each target as a `possible call`. Between the same two nodes a certain call wins.
        // With the compiler's index, a caller in a file the index covers takes the compiler's calls instead.
        let compiled = index.map { CompilerCallMapping(index: $0, resolver: resolver, paths: Set(scanned.keys)) }
        var callLinks: [String: [String: Bool]] = [:]
        for (index, declaration) in resolver.declarations.enumerated() where callers.contains(declaration.kind) {
            let caller = nodes[nodeIndices[index]].id
            var unresolved = Set<String>()
            // Each call site's targets, resolved once for the flow and, without the compiler, for the links.
            let siteTargets = declaration.callSites.map { resolver.resolve($0, from: index) }
            let flow = FunctionFlow(conditions: declaration.conditions, actions: zip(declaration.callSites, siteTargets).map { call, targets in
                FunctionFlow.Action(name: call.name, line: call.line, column: call.column, parent: call.scope,
                                    targets: targets.map { nodes[nodeIndices[$0]].id }, source: call.source)
            })
            if !flow.isEmpty { nodes[nodeIndices[index]].properties[FunctionFlow.property] = flow.lines }
            if let compiled, compiled.covers(index) {
                for target in compiled.targets[index] ?? [] {
                    callLinks[caller, default: [:]][nodes[nodeIndices[target]].id] = true
                }
                unresolved = compiled.unresolved[index] ?? []
                if !unresolved.isEmpty { nodes[nodeIndices[index]].properties["unresolvedCalls"] = unresolved.sorted() }
                continue
            }
            for (call, targets) in zip(declaration.callSites, siteTargets) {
                let certain = resolver.isCertain(targets)
                if targets.isEmpty {
                    if case let .type(type) = call.base, call.name == "init" { unresolved.insert(type) } else { unresolved.insert(call.name) }
                }
                for target in targets {
                    callLinks[caller, default: [:]][nodes[nodeIndices[target]].id, default: false] = callLinks[caller]?[nodes[nodeIndices[target]].id] == true || certain
                }
            }
            if !unresolved.isEmpty { nodes[nodeIndices[index]].properties["unresolvedCalls"] = unresolved.sorted() }
        }
        for (caller, targets) in callLinks {
            for (target, certain) in targets {
                links.insert(GraphLink(from: caller, to: target, type: GraphBuiltins.calls.id,
                                       label: certain ? GraphBuiltins.certainCallLabel : GraphBuiltins.callLabel))
            }
        }
        let usedTypes = Set(nodes.map(\.type))
        let nodeTypes = ([GraphBuiltins.file] + typeOrder.compactMap { declarationTypes[$0] } + [externalType])
            .filter { usedTypes.contains($0.id) }
        let usedLinks = Set(links.map(\.type))
        let linkTypes = [GraphBuiltins.contains, GraphBuiltins.calls, extends, conforms, inherits].filter { usedLinks.contains($0.id) }
        let document = GraphDocument(
            title: project, nodeTypes: nodeTypes, linkTypes: linkTypes, nodes: nodes,
            links: links.sorted { ($0.from, $0.to, $0.type) < ($1.from, $1.to, $1.type) })
        try document.validate()
        return (document, compiled?.fallbackFiles ?? [])
    }
}

/// The compiler's calls (``CompilerCallIndex``, with map paths) placed on the scanner's declarations.
///
/// A definition is the scanner's declaration in the same file and on the same line, of a matching kind and, when
/// several are there, with the same name (the compiler records a name's position, the scanner its keyword's).
/// Callers are functions, initializers, deinitializers and subscripts, as in the syntactic map (calls in property
/// accessors are left out there too). A call links to a function, an initializer or a type (a memberwise
/// initializer); a call to anything else, or to something outside the project, links nowhere and its name is listed
/// as unresolved, operators excepted.
///
/// The compiler builds one clause of each `#if` block; the map, like the scanner, keeps them all. A target written
/// once per clause (``SwiftCallResolver/isCertain(_:)``) also links its twins, and a caller in a clause the compiler
/// left out (a conditional declaration that is none of the index's ``CompilerCallIndex/definitions``) keeps its
/// syntactic calls.
struct CompilerCallMapping {
    /// Targets per caller, as indices into the resolver's declarations.
    private(set) var targets: [Int: Set<Int>] = [:]
    /// Called names that link nowhere, per caller.
    private(set) var unresolved: [Int: Set<String>] = [:]
    /// The scanned files that keep the syntactic calls, sorted.
    let fallbackFiles: [String]
    private let fallback: Set<String>
    /// Conditional declarations the compiler built.
    private var built: Set<Int> = []
    private let resolver: SwiftCallResolver

    private static let callerKinds: Set<SwiftDeclaration.Kind> = [.function, .initializer, .deinit, .subscript]
    private static let targetKinds: Set<SwiftDeclaration.Kind> = [.function, .initializer, .struct, .class, .enum, .actor]

    init(index: CompilerCallIndex, resolver: SwiftCallResolver, paths: Set<String>) {
        self.resolver = resolver
        var byLine: [String: [Int]] = [:]
        /// Declarations written once per clause of an `#if` block, by block, name and kind.
        var twins: [String: [Int]] = [:]
        func twinKey(_ declaration: SwiftDeclaration) -> String? {
            declaration.conditionalBranch.map { "\($0.block)\u{0}\(declaration.qualifiedName)\u{0}\(declaration.kind.rawValue)\u{0}\(declaration.isStatic)" }
        }
        for (position, declaration) in resolver.declarations.enumerated() {
            byLine["\(declaration.path):\(declaration.line)", default: []].append(position)
            if let key = twinKey(declaration) { twins[key, default: []].append(position) }
        }
        func declaration(for definition: CompilerCallIndex.Definition) -> Int? {
            let candidates = (byLine["\(definition.path):\(definition.line)"] ?? []).filter {
                Self.matches(resolver.declarations[$0].kind, definition.kind)
            }
            if candidates.count == 1 { return candidates[0] }
            let named = candidates.filter { resolver.declarations[$0].name == definition.name }
            if named.count == 1 { return named[0] }
            // Two declarations of one name on a line: the one whose keyword comes last before the name.
            return (named.isEmpty ? candidates : named).filter { resolver.declarations[$0].column <= definition.column }
                .max { resolver.declarations[$0].column < resolver.declarations[$1].column }
        }
        for definition in index.definitions {
            if let position = declaration(for: definition), resolver.declarations[position].conditionalBranch != nil {
                built.insert(position)
            }
        }
        var fallback = paths.subtracting(index.files)
        for call in index.calls where paths.contains(call.caller.path) && !fallback.contains(call.caller.path) {
            // Property accessors make no calls in the map, as in the syntactic one.
            guard [.function, .initializer, .deinitializer, .subscript].contains(call.caller.kind) else { continue }
            guard let caller = declaration(for: call.caller) else {
                // The scanner and the compiler disagree about this file: keep its syntactic calls.
                fallback.insert(call.caller.path)
                continue
            }
            guard Self.callerKinds.contains(resolver.declarations[caller].kind) else { continue }
            if resolver.declarations[caller].conditionalBranch != nil { built.insert(caller) }
            switch call.target {
            case let .project(definition):
                if let target = declaration(for: definition), Self.targetKinds.contains(resolver.declarations[target].kind) {
                    targets[caller, default: []].insert(target)
                    if let key = twinKey(resolver.declarations[target]), let alternatives = twins[key],
                       resolver.isCertain(alternatives) {
                        targets[caller, default: []].formUnion(alternatives)
                    }
                } else if Self.isNamed(definition.name) {
                    unresolved[caller, default: []].insert(CompilerCallIndex.baseName(definition.name))
                }
            case let .external(name):
                if Self.isNamed(name) { unresolved[caller, default: []].insert(name) }
            }
        }
        self.fallback = fallback
        fallbackFiles = fallback.sorted()
    }

    /// A name rather than an operator (`+`, `==`).
    private static func isNamed(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first else { return false }
        return first == "_" || first == "`" || CharacterSet.letters.contains(first)
    }

    /// Whether the calls of the declaration at `index` (in the resolver) come from the compiler: its file is
    /// covered, and it is not in an `#if` clause the compiler left out.
    func covers(_ index: Int) -> Bool {
        let declaration = resolver.declarations[index]
        // The compiler records an event closure's calls on the declaration around it: events keep their syntactic calls.
        guard !fallback.contains(declaration.path), declaration.kind != .event else { return false }
        return declaration.conditionalBranch == nil || built.contains(index)
    }

    private static func matches(_ kind: SwiftDeclaration.Kind, _ compiled: CompilerCallIndex.Kind) -> Bool {
        switch compiled {
        case .type: SwiftCallResolver.typeKinds.contains(kind)
        case .function: kind == .function
        case .initializer: kind == .initializer
        case .deinitializer: kind == .deinit
        case .subscript: kind == .subscript
        case .property: kind == .property || kind == .case
        case .other: kind == .case
        }
    }
}

// MARK: - JSON

/// A graph saved in the neutral JSON format (see the package README).
struct JSONGraphSource: GraphSource {
    let url: URL

    var displayName: String { url.deletingPathExtension().lastPathComponent }

    func load() throws -> GraphDocument {
        try GraphJSON.decode(Data(contentsOf: url))
    }

    static func export(_ document: GraphDocument, to url: URL) throws {
        try GraphJSON.encode(document).write(to: url, options: .atomic)
    }
}

// MARK: - Markdown notes

/// A folder of Markdown notes: each `.md` / `.markdown` file is a node, grouped by its folder, and every `[[note]]`,
/// `[[note|alias]]` or `[[note#heading]]` link is a link. A link to a note that does not exist becomes an
/// “unresolved” node, like a ghost node in a notes app.
struct MarkdownNotesGraphSource: GraphSource {
    let folder: URL

    var displayName: String { folder.lastPathComponent }

    static let noteType = GraphNodeType(id: "note", name: "Note", symbol: "doc.text")
    static let unresolvedType = GraphNodeType(id: "unresolved", name: "Unresolved", colorHex: "#8E99AA", symbol: "questionmark.circle")
    static let linkType = GraphLinkType(id: "wikilink", name: "Wiki link")
    static let rootGroup = "Notes"

    private struct Note {
        let id: String
        let relativePath: String
        let stem: String
        let text: String
    }

    func load() throws -> GraphDocument {
        let root = folder.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw GraphModelError.invalid("The selected notes folder does not exist.")
        }
        var enumerationError: Error?
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles],
            errorHandler: { _, error in enumerationError = error; return false }
        ) else {
            throw GraphModelError.invalid("Cannot enumerate the selected notes folder.")
        }
        var notes: [Note] = []
        for case let url as URL in enumerator where ["md", "markdown"].contains(url.pathExtension.lowercased()) {
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            let relative = String(url.standardizedFileURL.path.dropFirst(root.path.count + 1))
            notes.append(Note(id: "note:\(relative)", relativePath: relative, stem: url.deletingPathExtension().lastPathComponent,
                              text: try String(contentsOf: url, encoding: .utf8)))
        }
        if let enumerationError { throw enumerationError }
        guard !notes.isEmpty else { throw GraphModelError.invalid("No Markdown notes (.md) found in the folder.") }
        notes.sort { $0.relativePath < $1.relativePath }

        var nodes: [GraphNode] = []
        var lookup: [String: String] = [:]
        for note in notes {
            let title = Self.title(of: note.text) ?? note.stem
            let directory = (note.relativePath as NSString).deletingLastPathComponent
            nodes.append(GraphNode(id: note.id, label: title, type: Self.noteType.id,
                                   group: directory.isEmpty ? Self.rootGroup : directory,
                                   summary: Self.summary(of: note.text), source: GraphSourceLocation(path: note.relativePath)))
            // A link may name the file, its path without extension, or its title; the first note claims a name.
            for key in [note.stem, (note.relativePath as NSString).deletingPathExtension, title] {
                let normalized = key.lowercased()
                if lookup[normalized] == nil { lookup[normalized] = note.id }
            }
        }

        var links: [GraphLink] = []
        var seen = Set<String>()
        var unresolved: [String: GraphNode] = [:]
        let pattern = try Regex(#"\[\[([^\[\]]+)\]\]"#)
        for note in notes {
            for match in note.text.matches(of: pattern) {
                guard let inner = match.output[1].substring else { continue }
                var target = String(inner.split(separator: "|", maxSplits: 1).first ?? "")
                target = String(target.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
                target = target.trimmingCharacters(in: .whitespaces)
                guard !target.isEmpty else { continue }
                let key = target.lowercased()
                let destination: String
                if let id = lookup[key] ?? lookup[(key as NSString).deletingPathExtension] {
                    destination = id
                } else {
                    destination = "unresolved:\(key)"
                    if unresolved[destination] == nil {
                        unresolved[destination] = GraphNode(id: destination, label: target, type: Self.unresolvedType.id,
                                                            group: "Unresolved")
                    }
                }
                guard destination != note.id, seen.insert("\(note.id)\u{0}\(destination)").inserted else { continue }
                links.append(GraphLink(from: note.id, to: destination, type: Self.linkType.id))
            }
        }
        nodes += unresolved.values.sorted { $0.id < $1.id }
        let document = GraphDocument(title: root.lastPathComponent, origin: root.path,
                                     nodeTypes: unresolved.isEmpty ? [Self.noteType] : [Self.noteType, Self.unresolvedType],
                                     linkTypes: [Self.linkType], nodes: nodes, links: links)
        try document.validate()
        return document
    }

    /// The first level-one heading (`# Title`).
    static func title(of text: String) -> String? {
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("# ") {
                let title = trimmed.dropFirst(2).trimmingCharacters(in: .whitespaces)
                if !title.isEmpty { return title }
            }
        }
        return nil
    }

    /// The first paragraph that is not a heading, up to 280 characters.
    static func summary(of text: String) -> String? {
        var paragraph: [String] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                if !paragraph.isEmpty { break }
                continue
            }
            if trimmed.hasPrefix("#") {
                if !paragraph.isEmpty { break }
                continue
            }
            paragraph.append(trimmed)
        }
        let joined = paragraph.joined(separator: " ")
        guard !joined.isEmpty else { return nil }
        return joined.count > 280 ? String(joined.prefix(279)) + "…" : joined
    }
}
