import Foundation

struct ProjectMap: Codable, Equatable, Sendable {
    struct Node: Codable, Equatable, Sendable {
        enum Kind: String, Codable, Sendable { case file, function, custom }
        let id: String
        let kind: Kind
        var name: String
        var path: String
        let line: Int?
        var documentation: String?
        let inputs: [String]
        let output: String?
        var unresolvedCalls: [String]
        var module: String? = nil
        var x: Double? = nil
        var y: Double? = nil
        var colorHex: String? = nil
        var symbolName: String? = nil
        /// The neutral node type, when it is not the kind's default (`file`, `function`, `node`).
        var type: String? = nil
        /// Source facts other than inputs, output and unresolved calls.
        var properties: [String: [String]]? = nil
    }

    struct Edge: Codable, Equatable, Hashable, Sendable {
        enum Kind: String, Codable, Sendable { case contains, candidateCall, connection }
        let from: String
        let to: String
        let kind: Kind
        var label: String? = nil
        /// The neutral link type of a `connection`, when it is not `connection`.
        var type: String? = nil
        /// The card rows the link joins in the Cards view (see ``CardPortLayout``); `nil` joins the whole node.
        var sourcePort: String? = nil
        var targetPort: String? = nil
    }

    let version: Int
    let project: String
    var nodes: [Node]
    var edges: [Edge]
    var editable: Bool? = nil
    var sourceDirectory: String? = nil
    /// The node and link types the map declares; `nil` in maps written before types existed.
    var nodeTypes: [GraphNodeType]? = nil
    var linkTypes: [GraphLinkType]? = nil
    /// What the user left out when the map was generated; `nil` when nothing was (and in maps written before
    /// selections existed). Refreshing from the sources leaves the same things out.
    var selection: MapSelection? = nil
    /// Where the calls come from, when the generator asked the compiler (``CallResolution``); `nil` in maps whose
    /// calls were estimated from syntax without asking, and in maps written before the compiler step existed.
    var callResolution: CallResolution? = nil

    /// The module a file belongs to: the first folder below `Sources/<project>/`, or `Root` for a file directly in it.
    static func moduleName(forPath path: String) -> String {
        // The same as splitting on "/" and dropping empty parts, without building the parts: the third part, when
        // there is a fourth.
        let utf8 = path.utf8
        var part = 0
        var third: Range<String.Index>?
        var index = utf8.startIndex
        while index < utf8.endIndex {
            if utf8[index] == UInt8(ascii: "/") {
                index = utf8.index(after: index)
                continue
            }
            let start = index
            while index < utf8.endIndex && utf8[index] != UInt8(ascii: "/") { index = utf8.index(after: index) }
            part += 1
            if part == 3 { third = start..<index }
            if part == 4, let third { return String(path[third]) }
        }
        return "Root"
    }

    func validate() throws {
        guard version == 1, !project.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MapError.invalid("Unsupported map version or empty project name.")
        }
        let ids = Set(nodes.map(\.id))
        guard ids.count == nodes.count, (!nodes.isEmpty || editable == true),
              nodes.allSatisfy({ !$0.id.isEmpty && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                  && ($0.kind == .custom || !$0.path.isEmpty)
                  && ($0.line.map { $0 > 0 } ?? true)
                  && (($0.x == nil && $0.y == nil) || ($0.x?.isFinite == true && $0.y?.isFinite == true))
                  && ($0.colorHex.map { NodeAppearance.color(from: $0) != nil } ?? true)
                  && ($0.symbolName.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? true)
                  && ($0.module.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? true) }) else {
            throw MapError.invalid("The map has no nodes, duplicate IDs, or empty names.")
        }
        let byID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        let filePaths = nodes.filter { $0.kind == .file }.map(\.path)
        guard Set(filePaths).count == filePaths.count,
              edges.allSatisfy({ edge in
                  guard let from = byID[edge.from], let to = byID[edge.to] else { return false }
                  switch edge.kind {
                  case .contains: return from.kind == .file && to.kind == .function && from.path == to.path
                  case .candidateCall: return from.kind == .function && to.kind == .function
                  case .connection: return true
                  }
              }) else {
            throw MapError.invalid("The map has duplicate files or an invalid edge.")
        }
        try GraphDocument(map: self).validate()
    }

    enum MapError: LocalizedError {
        case invalid(String)
        var errorDescription: String? {
            switch self { case .invalid(let message): return message }
        }
    }
}

enum ProjectMapGenerator {
    static func generate(root: URL, output: URL) throws -> ProjectMap {
        let map = try generate(root: root)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(map).write(to: output, options: .atomic)
        return map
    }

    static func sourceDirectory(root: URL) throws -> URL {
        let selected = root.standardizedFileURL
        var candidates = [
            selected.appendingPathComponent("Sources/SwiftAttributeGraph", isDirectory: true),
            selected.appendingPathComponent("AttributeGraph/Sources/SwiftAttributeGraph", isDirectory: true),
        ]
        if selected.lastPathComponent == "Sources" {
            candidates.append(selected.appendingPathComponent("SwiftAttributeGraph", isDirectory: true))
        }
        if selected.lastPathComponent == "SwiftAttributeGraph",
           selected.deletingLastPathComponent().lastPathComponent == "Sources" {
            candidates.append(selected)
        }
        for directory in candidates {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory),
               isDirectory.boolValue {
                return directory
            }
        }
        throw ProjectMap.MapError.invalid(
            "Could not find Sources/SwiftAttributeGraph in \"\(selected.path)\". Select the AttributeGraph project folder, its Sources or SwiftAttributeGraph folder, or the Frameworks Swift folder."
        )
    }

    static func generate(root: URL) throws -> ProjectMap {
        let directory = try sourceDirectory(root: root)
        return try generate(directory: directory, project: "SwiftAttributeGraph")
    }

    /// Maps a folder of Swift sources without asking: by default everything, as the studio always has.
    static func generateSwiftDirectory(_ root: URL, selection: MapSelection = .everything) throws -> ProjectMap {
        try map(from: analyzeSwiftDirectory(root), selection: selection)
    }

    private static func generate(directory: URL, project: String) throws -> ProjectMap {
        try map(from: analyze(directory: directory, project: project), selection: .everything)
    }

    /// Reads every Swift file below `directory` and resolves it, leaving nothing out. Files are read the way a
    /// refresh from the sources reads them (``SwiftCodeGraphSource/readSources(in:project:)``), so both give every
    /// declaration the same id, wherever the folder is reached through a symbolic link (`/var` → `/private/var`).
    private static func analyze(directory: URL, project: String) throws -> ProjectAnalysis {
        var analysis = try ProjectAnalysis.analyze(sources: SwiftCodeGraphSource.readSources(in: directory, project: project),
                                                   project: project)
        analysis.sourceDirectory = directory.path
        return analysis
    }

    /// The first step of mapping a folder: everything in it, counted, so the user can choose what to map. With a
    /// provider, the calls are verified by the compiler where it can (see
    /// ``ProjectAnalysis/analyze(sources:project:cache:verifyingCallsWith:request:)``); `control` lets the user skip
    /// that step, and `progress` hears what it is doing.
    static func analyzeSwiftDirectory(_ root: URL, callIndex provider: CallIndexProvider? = nil,
                                      control: CompilerStepControl? = nil,
                                      progress: @escaping @Sendable (String) -> Void = { _ in }) throws -> ProjectAnalysis {
        let directory = root.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw ProjectMap.MapError.invalid("The selected source folder does not exist.")
        }
        guard let provider else { return try analyze(directory: directory, project: directory.lastPathComponent) }
        let project = directory.lastPathComponent
        var cache = SwiftScanCache()
        var analysis = try ProjectAnalysis.analyze(
            sources: SwiftCodeGraphSource.readSources(in: directory, project: project), project: project, cache: &cache,
            verifyingCallsWith: provider,
            request: CallIndexRequest(sourceDirectory: directory, progress: progress, isCancelled: { control?.isCancelled ?? false }))
        analysis.sourceDirectory = directory.path
        return analysis
    }

    /// The second step: the map of what `selection` keeps (see ``ProjectAnalysis/document(for:)``). The map
    /// remembers the selection when it leaves something out.
    static func map(from analysis: ProjectAnalysis, selection: MapSelection) throws -> ProjectMap {
        var map = try ProjectMap(document: analysis.document(for: selection))
        map.sourceDirectory = analysis.sourceDirectory
        map.selection = selection.includesEverything ? nil : selection
        map.callResolution = analysis.callResolution
        return map
    }

    static func generate(sources: [String: String], project: String) throws -> ProjectMap {
        try ProjectMap(document: SwiftCodeGraphSource.document(sources: sources, project: project))
    }
}
