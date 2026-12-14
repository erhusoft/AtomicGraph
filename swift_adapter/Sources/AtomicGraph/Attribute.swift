//  AtomicGraph
//  Attribute.swift
//  Created by erhusoft on 2026-12-13.

import CAtomicGraph

/// Type-erased handle to an attribute in a `Graph`.
public struct AnyAttribute: Hashable, Sendable {
    /// The empty attribute handle, which does not identify a graph node.
    public static let `nil` = AnyAttribute(rawValue: 0)
    /// The ABI identifier represented by this erased handle.
    public let rawValue: UInt64

    /// Creates an erased handle from an ABI identifier.
    /// - Parameter rawValue: The attribute identifier; zero represents no attribute.
    public init(rawValue: UInt64) {
        self.rawValue = rawValue
    }
}

/// Typed handle to a reactive attribute in a `Graph`.
public struct Attribute<Value>: Hashable {
    /// The graph that owns this attribute.
    public let graph: Graph
    /// The attribute identifier within `graph`.
    public let id: atg_attr_id_t

    /// Returns this attribute as a type-erased handle.
    public var identifier: AnyAttribute { AnyAttribute(rawValue: id) }
    /// An alias for the type-erased `identifier`.
    public var erased: AnyAttribute { identifier }

    init(graph: Graph, id: atg_attr_id_t) {
        self.graph = graph
        self.id = id
    }

    /// Creates a mutable input attribute in `Subgraph.current`.
    /// - Parameter value: The initial input value, copied into the graph.
    /// - Parameter policy: The comparison policy used to cut propagation after equal writes.
    public init(value: Value, policy: ValuePolicy = .comparison(.equatableAlways)) {
        guard let sg = Subgraph.current else {
            preconditionFailure("attempting to create attribute with no subgraph")
        }
        let tid = sg.graph.typeID(for: Value.self)
        var out: atg_attr_id_t = 0
        withUnsafePointer(to: value) { ptr in
            atgCheck(atg_attr_create_input(sg.graph.handle, sg.id, tid, policy.cMode, ptr, &out))
        }
        self.graph = sg.graph
        self.id = out
    }

    /// Reads or writes the attribute's value.
    /// A read inside a rule records a dependency; a write updates the input and applies its comparison policy.
    public var value: Value {
        get {
            if let ctx = ActiveEvalContext.current {
                return ctx.read(self)
            }
            let tid = graph.typeID(for: Value.self)
            let buf = UnsafeMutablePointer<Value>.allocate(capacity: 1)
            defer { buf.deallocate() }
            atgCheck(atg_attr_get_value(graph.handle, id, tid, buf))
            return buf.move()
        }
        nonmutating set {
            let tid = graph.typeID(for: Value.self)
            var changed = false
            withUnsafePointer(to: newValue) { ptr in
                atgCheck(atg_attr_set_value(graph.handle, id, tid, ptr, &changed))
            }
        }
    }

    /// Reads the value outside any rule without tracking a dependency.
    public var wrappedValue: Value {
        get { value }
        nonmutating set { value = newValue }
    }

    /// Returns the current subgraph, or the graph root when no subgraph is current.
    public var subgraph: Subgraph {
        Subgraph.current ?? graph.rootSubgraph
    }

    /// Compares two handles by graph identity and attribute identifier.
    /// - Parameter lhs: The first attribute handle.
    /// - Parameter rhs: The second attribute handle.
    /// - Returns: Whether both handles identify the same attribute in the same graph.
    public static func == (lhs: Attribute<Value>, rhs: Attribute<Value>) -> Bool {
        lhs.graph === rhs.graph && lhs.id == rhs.id
    }

    /// Hashes the graph identity and attribute identifier.
    /// - Parameter hasher: The hasher to update.
    public func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(graph))
        hasher.combine(id)
    }
}
