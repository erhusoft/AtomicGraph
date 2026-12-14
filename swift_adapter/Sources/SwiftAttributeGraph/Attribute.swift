import CAtomicGraph

/// Type-erased handle to an attribute in a `Graph`.
public struct AnyAttribute: Hashable, Sendable {
    public static let `nil` = AnyAttribute(rawValue: 0)
    public let rawValue: UInt64

    public init(rawValue: UInt64) {
        self.rawValue = rawValue
    }
}

/// Typed handle to a reactive attribute in a `Graph`.
public struct Attribute<Value>: Hashable {
    public let graph: Graph
    public let id: atg_attr_id_t

    public var identifier: AnyAttribute { AnyAttribute(rawValue: id) }
    public var erased: AnyAttribute { identifier }

    init(graph: Graph, id: atg_attr_id_t) {
        self.graph = graph
        self.id = id
    }

    /// Creates a mutable input attribute in `Subgraph.current`.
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

    public var subgraph: Subgraph {
        Subgraph.current ?? graph.rootSubgraph
    }

    public static func == (lhs: Attribute<Value>, rhs: Attribute<Value>) -> Bool {
        lhs.graph === rhs.graph && lhs.id == rhs.id
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(graph))
        hasher.combine(id)
    }
}
