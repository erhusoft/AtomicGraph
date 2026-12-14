//  AtomicGraph
//  Graph.swift
//  Created by erhusoft on 2026-12-13.

import CAtomicGraph
import Foundation

/// Reactive attribute graph backed by `AtomicGraph` (C11 ABI).
public final class Graph {
    let handle: OpaquePointer
    let types = TypeRegistry()

    /// Creates an empty graph and takes ownership of its C ABI handle.
    public init() {
        var ptr: OpaquePointer?
        atgCheck(atg_graph_create(&ptr))
        self.handle = ptr!
    }

    deinit {
        atg_graph_destroy(handle)
    }

    /// Returns the root subgraph, whose lifetime is managed by the graph.
    public var rootSubgraph: Subgraph {
        var id: atg_subgraph_id_t = 0
        atgCheck(atg_graph_root_subgraph(handle, &id))
        return Subgraph(graph: self, id: id)
    }

    /// Invalidates the graph and all of its attributes and subgraphs.
    public func invalidate() {
        atgCheck(atg_graph_invalidate(handle))
    }

    func typeID<T>(for type: T.Type) -> atg_type_id_t {
        types.typeID(for: type, in: handle)
    }
}

/// Lifetime and invalidation container for attributes.
public struct Subgraph: Hashable {
    /// The graph that owns this subgraph.
    public let graph: Graph
    /// The subgraph identifier within `graph`.
    public let id: atg_subgraph_id_t

    private static let currentKey = "SwiftAttributeGraph.Subgraph.current"

    /// The subgraph used for attribute creation on the current thread; `apply(_:)` restores the previous value.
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

    /// Creates a child of the graph root.
    /// - Parameter graph: The graph that will own the new subgraph.
    public init(graph: Graph) {
        var out: atg_subgraph_id_t = 0
        atgCheck(atg_subgraph_create(graph.handle, graph.rootSubgraph.id, &out))
        self.graph = graph
        self.id = out
    }

    /// Whether this subgraph has not been invalidated.
    public var isValid: Bool {
        var valid = false
        if atg_subgraph_is_valid(graph.handle, id, &valid) != ATG_OK { return false }
        return valid
    }

    /// Invalidates this subgraph and the attributes it owns.
    public func invalidate() {
        atgCheck(atg_subgraph_invalidate(graph.handle, id))
    }

    /// Adds a tagged child edge to the subgraph hierarchy.
    /// - Parameter child: The subgraph to attach as a child.
    /// - Parameter tag: The edge tag used by subgraph traversal.
    public func addChild(_ child: Subgraph, tag: UInt8 = 0) {
        atgCheck(atg_subgraph_add_child(graph.handle, id, child.id, tag))
    }

    /// Removes a child edge from the subgraph hierarchy.
    /// - Parameter child: The child subgraph to detach.
    public func removeChild(_ child: Subgraph) {
        atgCheck(atg_subgraph_remove_child(graph.handle, id, child.id))
    }

    /// Runs a closure with this subgraph as the thread-local current subgraph.
    /// - Parameter body: The work to perform; attributes created inside it belong to this subgraph.
    /// - Returns: The value produced by `body`. The previous current subgraph is restored afterward.
    @discardableResult
    public func apply<Result>(_ body: () throws -> Result) rethrows -> Result {
        let prev = Subgraph.current
        Subgraph.current = self
        defer { Subgraph.current = prev }
        return try body()
    }

    /// Compares subgraphs by graph identity and subgraph identifier.
    /// - Parameter lhs: The first subgraph.
    /// - Parameter rhs: The second subgraph.
    /// - Returns: Whether both handles identify the same subgraph.
    public static func == (lhs: Subgraph, rhs: Subgraph) -> Bool {
        lhs.graph === rhs.graph && lhs.id == rhs.id
    }

    /// Hashes the graph identity and subgraph identifier.
    /// - Parameter hasher: The hasher to update.
    public func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(graph))
        hasher.combine(id)
    }
}
