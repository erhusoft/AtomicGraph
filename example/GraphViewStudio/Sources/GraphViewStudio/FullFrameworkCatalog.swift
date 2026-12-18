import AppKit

/// The call map's “Full Framework” mode: one node per SwiftAttributeGraph source file, built when first used by
/// ``FrameworkCatalogGenerator`` from the sources themselves, so it can never fall behind the framework.
///
/// The sources are looked up next to this package (`../../AttributeGraph/Sources/SwiftAttributeGraph`); without
/// them the catalog is empty.
enum FullFrameworkCatalog {
    static let catalog: FrameworkCatalogGenerator.Catalog = {
        guard let directory = try? ProjectMapGenerator.sourceDirectory(root: SourceDocumentation().root),
              let catalog = try? FrameworkCatalogGenerator.catalog(directory: directory, project: "SwiftAttributeGraph") else {
            return FrameworkCatalogGenerator.Catalog(modules: [], files: [], references: [])
        }
        return catalog
    }()

    static var modules: [String] { catalog.modules }

    static func layer(for module: String) -> CallMapLayer { FrameworkCatalogGenerator.layer(for: module) }

    static func makeNodes() -> [CallMapNode] { FrameworkCatalogGenerator.nodes(for: catalog) }

    static func makeEdges() -> [CallMapEdge] {
        catalog.references.map { CallMapEdge(from: $0.from, to: $0.to, label: $0.label) }
    }
}
