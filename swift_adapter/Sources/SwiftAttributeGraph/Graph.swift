import CAtomicGraph
import Foundation

/// Reactive attribute graph backed by `AtomicGraph` (C11 ABI).
public final class Graph {
    let handle: OpaquePointer
    let types = TypeRegistry()

    public init() {
        var ptr: OpaquePointer?
        atgCheck(atg_graph_create(&ptr))
        self.handle = ptr!
    }

    deinit {
        atg_graph_destroy(handle)
    }

    public var rootSubgraph: Subgraph {
        var id: atg_subgraph_id_t = 0
        atgCheck(atg_graph_root_subgraph(handle, &id))
        return Subgraph(graph: self, id: id)
    }

    public func invalidate() {
        atgCheck(atg_graph_invalidate(handle))
    }

    func typeID<T>(for type: T.Type) -> atg_type_id_t {
        types.typeID(for: type, in: handle)
    }
}

/// Lifetime and invalidation container for attributes.
public struct Subgraph: Hashable {
    public let graph: Graph
    public let id: atg_subgraph_id_t

    private static let currentKey = "SwiftAttributeGraph.Subgraph.current"

    public static var current: Subgraph? {
        get { Thread.current.threadDictionary[currentKey] as? Subgraph }
        set {
            if let newValue {
                Thread.current.threadDictionary[currentKey] = newValue
            } else {
                Thread.current.threadDictionary.removeObject(forKey: currentKey)
            }
        }
    }

    init(graph: Graph, id: atg_subgraph_id_t) {
        self.graph = graph
        self.id = id
    }

    public init(graph: Graph) {
        var out: atg_subgraph_id_t = 0
        atgCheck(atg_subgraph_create(graph.handle, graph.rootSubgraph.id, &out))
        self.graph = graph
        self.id = out
    }

    public var isValid: Bool {
        var valid = false
        if atg_subgraph_is_valid(graph.handle, id, &valid) != ATG_OK { return false }
        return valid
    }

    public func invalidate() {
        atgCheck(atg_subgraph_invalidate(graph.handle, id))
    }

    public func addChild(_ child: Subgraph, tag: UInt8 = 0) {
        atgCheck(atg_subgraph_add_child(graph.handle, id, child.id, tag))
    }

    public func removeChild(_ child: Subgraph) {
        atgCheck(atg_subgraph_remove_child(graph.handle, id, child.id))
    }

    @discardableResult
    public func apply<Result>(_ body: () throws -> Result) rethrows -> Result {
        let prev = Subgraph.current
        Subgraph.current = self
        defer { Subgraph.current = prev }
        return try body()
    }

    public static func == (lhs: Subgraph, rhs: Subgraph) -> Bool {
        lhs.graph === rhs.graph && lhs.id == rhs.id
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(graph))
        hasher.combine(id)
    }
}
