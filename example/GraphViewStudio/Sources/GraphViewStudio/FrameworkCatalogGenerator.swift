import AppKit
import SwiftParser
import SwiftSyntax

/// Builds the “Full Framework” catalog (one node per Swift file, grouped by its top folder, with an edge wherever a
/// file names a type declared in another) from swift-syntax. ``FullFrameworkCatalog`` runs it on the framework's
/// sources when the mode is first shown.
enum FrameworkCatalogGenerator {
    struct File: Equatable, Sendable {
        let id: String
        let title: String
        let subtitle: String
        let module: String
        let path: String
        let lines: Int
        let summary: String
    }

    struct Reference: Equatable, Hashable, Sendable {
        let from: String
        let to: String
        let label: String
    }

    struct Catalog: Equatable, Sendable {
        let modules: [String]
        let files: [File]
        let references: [Reference]
    }

    static let rootModule = "Root"
    static let summaryLength = 110

    /// The layer a module is drawn in; the generated catalog uses this too.
    static func layer(for module: String) -> CallMapLayer {
        switch module {
        case "Root", "Attribute", "Identity", "Rule": .publicAPI
        case "Tracking": .fastPathTLS
        case "Graph", "Update": .updateEngine
        case "Comparison": .comparison
        case "Node", "Storage", "Subgraph", "Tree": .storageSoA
        default: .tracingDebug
        }
    }

    static func catalog(directory: URL, project: String) throws -> Catalog {
        try catalog(sources: SwiftCodeGraphSource.readSources(in: directory.standardizedFileURL, project: project), project: project)
    }

    /// `sources` is keyed by `Sources/<project>/<relative path>`, like ``SwiftCodeGraphSource/readSources(in:project:)``.
    static func catalog(sources: [String: String], project: String) throws -> Catalog {
        let prefix = "Sources/\(project)/"
        struct Parsed {
            var file: File
            var declared: [String]
            var referenced: Set<String>
        }
        var parsed: [Parsed] = []
        var usedIDs = Set<String>()
        for path in sources.keys.sorted() {
            guard let source = sources[path] else { continue }
            let tree = Parser.parse(source: source)
            guard !tree.hasError else { throw GraphModelError.invalid("Syntax errors in \(path); the catalog was not generated.") }
            let relative = path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
            var components = relative.split(separator: "/").map(String.init)
            let fileName = components.removeLast()
            let stem = (fileName as NSString).deletingPathExtension
            let module = components.first ?? rootModule
            var id = "file_" + (components + [stem]).map(identifierPart).joined(separator: "_")
            if usedIDs.contains(id) {
                var suffix = 2
                while usedIDs.contains("\(id)_\(suffix)") { suffix += 1 }
                id = "\(id)_\(suffix)"
            }
            usedIDs.insert(id)

            let (declared, extended) = topLevelTypes(in: tree)
            let subtitle: String
            if !declared.isEmpty {
                subtitle = abbreviated(declared)
            } else if !extended.isEmpty {
                subtitle = "ext " + abbreviated(extended)
            } else {
                subtitle = stem
            }
            let visitor = TypeReferenceVisitor(viewMode: .sourceAccurate)
            visitor.walk(tree)
            let lines = source.isEmpty ? 0 : source.reduce(0) { $1 == "\n" ? $0 + 1 : $0 } + (source.hasSuffix("\n") ? 0 : 1)
            parsed.append(Parsed(file: File(id: id, title: fileName, subtitle: subtitle, module: module, path: path,
                                            lines: lines, summary: summary(of: tree)),
                                 declared: declared, referenced: visitor.names))
        }

        var declaringFile: [String: String] = [:]
        for entry in parsed {
            for name in entry.declared where declaringFile[name] == nil { declaringFile[name] = entry.file.id }
        }
        var references: [Reference] = []
        for entry in parsed {
            var labels: [String: [String]] = [:]
            for name in entry.referenced {
                guard let target = declaringFile[name], target != entry.file.id else { continue }
                labels[target, default: []].append(name)
            }
            for (target, names) in labels {
                references.append(Reference(from: entry.file.id, to: target, label: names.sorted().joined(separator: ", ")))
            }
        }
        references.sort { ($0.from, $0.to) < ($1.from, $1.to) }

        let modules = Array(Set(parsed.map(\.file.module))).sorted {
            (layer(for: $0).rawValue, $0 == rootModule ? 0 : 1, $0) < (layer(for: $1).rawValue, $1 == rootModule ? 0 : 1, $1)
        }
        return Catalog(modules: modules, files: parsed.map(\.file), references: references)
    }

    /// Call-map nodes: one column per module, files stacked in path order.
    static func nodes(for catalog: Catalog) -> [CallMapNode] {
        let colStep: CGFloat = 260
        let rowStep: CGFloat = 94
        var rows: [String: Int] = [:]
        return catalog.files.map { file in
            let column = CGFloat(catalog.modules.firstIndex(of: file.module) ?? 0)
            let row = rows[file.module, default: 0]
            rows[file.module] = row + 1
            let position = NSPoint(x: 60 + column * colStep, y: 90 + CGFloat(row) * rowStep)
            return CallMapNode(id: file.id, title: file.title, subtitle: file.subtitle, layer: layer(for: file.module),
                               moduleName: file.module, filePath: file.path, perfBadge: "\(file.lines) lines",
                               summary: file.summary, position: position, defaultPosition: position)
        }
    }

    // MARK: Parsing

    /// Type names declared at file scope (inside `#if` too), and the types extended there.
    private static func topLevelTypes(in tree: SourceFileSyntax) -> (declared: [String], extended: [String]) {
        var declared: [String] = []
        var extended: [String] = []
        var pending: [CodeBlockItemListSyntax] = [tree.statements]
        while !pending.isEmpty {
            let list = pending.removeFirst()
            for item in list {
                let decl = item.item
                if let ifConfig = decl.as(IfConfigDeclSyntax.self) {
                    for clause in ifConfig.clauses {
                        if case let .statements(statements)? = clause.elements { pending.append(statements) }
                    }
                } else if let name = typeName(of: decl), !declared.contains(name) {
                    declared.append(name)
                } else if let ext = decl.as(ExtensionDeclSyntax.self) {
                    let name = ext.extendedType.trimmedDescription
                    if !extended.contains(name) { extended.append(name) }
                }
            }
        }
        return (declared, extended.filter { !declared.contains($0) })
    }

    private static func typeName(of node: some SyntaxProtocol) -> String? {
        if let decl = node.as(StructDeclSyntax.self) { return decl.name.text }
        if let decl = node.as(ClassDeclSyntax.self) { return decl.name.text }
        if let decl = node.as(EnumDeclSyntax.self) { return decl.name.text }
        if let decl = node.as(ProtocolDeclSyntax.self) { return decl.name.text }
        if let decl = node.as(ActorDeclSyntax.self) { return decl.name.text }
        if let decl = node.as(TypeAliasDeclSyntax.self) { return decl.name.text }
        return nil
    }

    /// The first paragraph of the file's first doc comment, shortened.
    private static func summary(of tree: SourceFileSyntax) -> String {
        for token in tree.tokens(viewMode: .sourceAccurate) {
            guard let comment = SwiftDocumentation.comment(in: token.leadingTrivia) else { continue }
            var paragraph: [String] = []
            for line in comment.split(separator: "\n", omittingEmptySubsequences: false) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty { if paragraph.isEmpty { continue } else { break } }
                paragraph.append(trimmed)
            }
            let text = paragraph.joined(separator: " ")
            guard !text.isEmpty else { continue }
            return text.count > summaryLength ? String(text.prefix(summaryLength)) : text
        }
        return "No documentation comment in this file."
    }

    private static func abbreviated(_ names: [String]) -> String {
        names.prefix(2).joined(separator: ", ") + (names.count > 2 ? "…" : "")
    }

    private static func identifierPart(_ text: String) -> String {
        String(text.map { $0.isLetter || $0.isNumber ? $0 : "_" })
    }
}

/// Collects the names a file uses as types (`[Node]`, `extension Graph`) or calls like types (`Graph()`).
private final class TypeReferenceVisitor: SyntaxVisitor {
    var names = Set<String>()

    override func visit(_ node: IdentifierTypeSyntax) -> SyntaxVisitorContinueKind {
        names.insert(node.name.text)
        return .visitChildren
    }

    override func visit(_ node: DeclReferenceExprSyntax) -> SyntaxVisitorContinueKind {
        let name = node.baseName.text
        if name.first?.isUppercase == true { names.insert(name) }
        return .visitChildren
    }
}
