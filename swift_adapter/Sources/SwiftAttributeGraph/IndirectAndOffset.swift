import CAtomicGraph

/// Byte offset from `Root` to `Member` for `Attribute[offset:]`.
public struct PointerOffset<Root, Member>: Sendable {
    public let byteOffset: Int

    public init(byteOffset: Int) {
        self.byteOffset = byteOffset
    }

    public static func of(_ keyPath: (inout Root) -> Member) -> PointerOffset<Root, Member> {
        let base = UnsafeMutablePointer<Root>.allocate(capacity: 1)
        defer { base.deallocate() }
        // Caller-provided closure returns a field; for POD/trivial offset computation we use offset(of:) or keyPath.
        fatalError("Use MemoryLayout<Root>.offset(of:) or PointerOffset(byteOffset:)")
    }

    public static func of(_ member: inout Member, in root: UnsafePointer<Root>) -> PointerOffset<Root, Member> {
        let dist = UnsafeRawPointer(bitPattern: Int(bitPattern: withUnsafePointer(to: &member) { UnsafeRawPointer($0) }))! - UnsafeRawPointer(root)
        return PointerOffset(byteOffset: dist)
    }
}

/// Mutable indirect attribute whose source can be redirected dynamically.
public struct IndirectAttribute<Value>: Hashable {
    public let graph: Graph
    public let id: atg_attr_id_t

    public var identifier: AnyAttribute { AnyAttribute(rawValue: id) }
    public var projectedValue: Attribute<Value> { Attribute(graph: graph, id: id) }

    public init(source: Attribute<Value>) {
        let sg = Subgraph.current ?? source.graph.rootSubgraph
        var out: atg_attr_id_t = 0
        atgCheck(atg_attr_create_indirect(sg.graph.handle, sg.id, source.id, MemoryLayout<Value>.size, &out))
        self.graph = sg.graph
        self.id = out
    }

    public var source: Attribute<Value> {
        get {
            var src: atg_attr_id_t = 0
            atgCheck(atg_indirect_get_source(graph.handle, id, &src))
            return Attribute(graph: graph, id: src)
        }
        nonmutating set {
            atgCheck(atg_indirect_set_source(graph.handle, id, newValue.id))
        }
    }

    public func resetSource() {
        atgCheck(atg_indirect_reset_source(graph.handle, id))
    }

    public var dependency: AnyAttribute? {
        get {
            var dep: atg_attr_id_t = 0
            atgCheck(atg_indirect_get_dependency(graph.handle, id, &dep))
            return dep == 0 ? nil : AnyAttribute(rawValue: dep)
        }
        nonmutating set {
            atgCheck(atg_indirect_set_dependency(graph.handle, id, newValue?.rawValue ?? 0))
        }
    }

    public static func == (lhs: IndirectAttribute<Value>, rhs: IndirectAttribute<Value>) -> Bool {
        lhs.graph === rhs.graph && lhs.id == rhs.id
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(graph))
        hasher.combine(id)
    }
}

/// Weak reference to an `Attribute<Value>` that becomes `nil` when its subgraph or terminal source dies.
public struct WeakAttribute<Value>: Hashable {
    public let graph: Graph
    public let weakId: atg_weak_attr_id_t

    public init(_ attribute: Attribute<Value>) {
        var out: atg_weak_attr_id_t = 0
        atgCheck(atg_weak_create(attribute.graph.handle, attribute.id, &out))
        self.graph = attribute.graph
        self.weakId = out
    }

    public var wrappedValue: Value? {
        let tid = graph.typeID(for: Value.self)
        let buf = UnsafeMutablePointer<Value>.allocate(capacity: 1)
        var hasVal = false
        atgCheck(atg_weak_get_value(graph.handle, weakId, tid, buf, &hasVal))
        if hasVal {
            let val = buf.move()
            buf.deallocate()
            return val
        }
        buf.deallocate()
        return nil
    }

    public var value: Value? { wrappedValue }

    public var attribute: Attribute<Value>? {
        var resolved: atg_attr_id_t = 0
        atgCheck(atg_weak_resolve(graph.handle, weakId, &resolved))
        return resolved != 0 ? Attribute(graph: graph, id: resolved) : nil
    }

    public static func == (lhs: WeakAttribute<Value>, rhs: WeakAttribute<Value>) -> Bool {
        lhs.graph === rhs.graph && lhs.weakId == rhs.weakId
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(graph))
        hasher.combine(weakId)
    }
}

extension Attribute {
    public func createIndirect(size: Int = MemoryLayout<Value>.size) -> Attribute<Value> {
        let sg = Subgraph.current ?? graph.rootSubgraph
        var out: atg_attr_id_t = 0
        atgCheck(atg_attr_create_indirect(graph.handle, sg.id, id, size, &out))
        return Attribute(graph: graph, id: out)
    }

    public func unsafeOffset<Member>(at byteOffset: Int,
                                     as _: Member.Type = Member.self,
                                     policy: ValuePolicy = .comparison(.bitwise)) -> Attribute<Member> {
        let sg = Subgraph.current ?? graph.rootSubgraph
        let memberTid = graph.typeID(for: Member.self)
        var out: atg_attr_id_t = 0
        atgCheck(atg_attr_create_offset(graph.handle, sg.id, id, memberTid, byteOffset, policy.cMode, &out))
        return Attribute<Member>(graph: graph, id: out)
    }

    public func unsafeCast<T>(to _: T.Type) -> Attribute<T> {
        Attribute<T>(graph: graph, id: id)
    }
}
