// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  IndirectAndOffset.swift
//  Created by erhusoft on 2026-12-13.

import CAtomicGraph

/// Byte offset from `Root` to `Member` for `Attribute[offset:]`.
public struct PointerOffset<Root, Member>: Sendable {
    /// The byte distance from a root value to the projected member.
    public let byteOffset: Int

    /// Creates an offset descriptor for a known layout.
    /// - Parameter byteOffset: The member offset in bytes.
    public init(byteOffset: Int) {
        self.byteOffset = byteOffset
    }

    /// This overload is unavailable and traps; use `init(byteOffset:)` with a known layout.
    /// - Parameter keyPath: An unused member accessor.
    /// - Returns: Never returns.
    public static func of(_ keyPath: (inout Root) -> Member) -> PointerOffset<Root, Member> {
        let base = UnsafeMutablePointer<Root>.allocate(capacity: 1)
        defer { base.deallocate() }
        // Caller-provided closure returns a field; for POD/trivial offset computation we use offset(of:) or keyPath.
        fatalError("Use MemoryLayout<Root>.offset(of:) or PointerOffset(byteOffset:)")
    }

    /// Computes the byte offset of a member relative to a root address.
    /// - Parameter member: A member stored inside the value addressed by `root`.
    /// - Parameter root: The address of the containing root value.
    /// - Returns: The offset descriptor for the member.
    public static func of(_ member: inout Member, in root: UnsafePointer<Root>) -> PointerOffset<Root, Member> {
        let dist = UnsafeRawPointer(bitPattern: Int(bitPattern: withUnsafePointer(to: &member) { UnsafeRawPointer($0) }))! - UnsafeRawPointer(root)
        return PointerOffset(byteOffset: dist)
    }
}

/// Mutable indirect attribute whose source can be redirected dynamically.
public struct IndirectAttribute<Value>: Hashable {
    /// The graph that owns this handle. The handle does not keep it alive.
    public var graph: Graph { link.graph }
    private let link: GraphLink
    /// The indirect attribute identifier within `graph`.
    public let id: atg_attr_id_t

    /// Returns this indirect attribute as a type-erased handle.
    public var identifier: AnyAttribute { AnyAttribute(rawValue: id) }
    /// Returns a typed handle that reads through the current indirect source.
    public var projectedValue: Attribute<Value> { Attribute(link: link, id: id) }

    /// Creates an indirect attribute that initially forwards to a source.
    /// - Parameter source: The initial source attribute. The new node belongs to the current subgraph or graph root.
    public init(source: Attribute<Value>) {
        let sg = Subgraph.current ?? source.graph.rootSubgraph
        var out: atg_attr_id_t = 0
        atgCheck(atg_attr_create_indirect(sg.graph.handle, sg.id, source.id, MemoryLayout<Value>.size, &out))
        self.link = sg.link
        self.id = out
    }

    /// Gets or redirects the source attribute; a new source changes future reads and dependencies.
    ///
    /// If the source goes, the attribute follows its first one again, or nothing if that one is gone too. Given a part of a
    /// value, it follows that part also once the attribute of the part is gone, and its source is the attribute with the
    /// whole value: of the type of the part it has only the name, and to read it stops the program.
    public var source: Attribute<Value> {
        get {
            var src: atg_attr_id_t = 0
            atgCheck(atg_indirect_get_source(graph.handle, id, &src))
            return Attribute(link: graph.owner(of: src).map { GraphLink($0.graph) } ?? link, id: src)
        }
        nonmutating set {
            atgCheck(atg_indirect_set_source(graph.handle, id, newValue.id))
        }
    }

    /// Follows the first source again, or nothing if it is gone. Who reads the attribute runs again.
    public func resetSource() {
        atgCheck(atg_indirect_reset_source(graph.handle, id))
    }

    /// Gets or sets an additional dependency; `nil` removes that dependency.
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

    /// Compares indirect handles, which are the same through any of the graphs that share their storage.
    /// - Parameter lhs: The first indirect handle.
    /// - Parameter rhs: The second indirect handle.
    /// - Returns: Whether both handles identify the same indirect attribute.
    public static func == (lhs: IndirectAttribute<Value>, rhs: IndirectAttribute<Value>) -> Bool {
        lhs.id == rhs.id && lhs.link.sharesStorage(with: rhs.link)
    }

    /// Hashes the handle identifier, which has that of the storage.
    /// - Parameter hasher: The hasher to update.
    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

/// Weak reference to an `Attribute<Value>` that becomes `nil` when its subgraph or terminal source dies.
public struct WeakAttribute<Value>: Hashable {
    /// The graph that owns this handle. The handle does not keep it alive.
    public var graph: Graph { link.graph }
    private let link: GraphLink
    /// The weak-reference identifier within `graph`.
    public let weakId: atg_weak_attr_id_t

    /// Creates a weak reference that does not keep its target subgraph alive.
    /// - Parameter attribute: The attribute to reference weakly.
    public init(_ attribute: Attribute<Value>) {
        var out: atg_weak_attr_id_t = 0
        atgCheck(atg_weak_create(attribute.graph.handle, attribute.id, &out))
        self.link = attribute.link
        self.weakId = out
    }

    /// Returns a copied value, or `nil` after the target or terminal source is invalidated or its graph is released.
    public var wrappedValue: Value? {
        guard let graph = link.graphIfAlive else { return nil }
        let tid = graph.typeID(for: Value.self)
        var hasVal = false
        if let ctx = ActiveEvalContext.current {
            atgCheck(atg_weak_get_value(graph.handle, weakId, tid, nil, &hasVal))
            return hasVal ? ctx.read(Attribute<Value>(graph: graph, id: weakId)) : nil
        }
        let buf = UnsafeMutablePointer<Value>.allocate(capacity: 1)
        atgCheck(atg_weak_get_value(graph.handle, weakId, tid, buf, &hasVal))
        if hasVal {
            let val = buf.move()
            buf.deallocate()
            return val
        }
        buf.deallocate()
        return nil
    }

    /// An alias for `wrappedValue`.
    public var value: Value? { wrappedValue }

    /// Resolves the weak reference to a live attribute, or returns `nil`, also after its graph is released.
    public var attribute: Attribute<Value>? {
        guard let graph = link.graphIfAlive else { return nil }
        var resolved: atg_attr_id_t = 0
        atgCheck(atg_weak_resolve(graph.handle, weakId, &resolved))
        return resolved != 0 ? Attribute(graph: graph, id: resolved) : nil
    }

    /// Compares weak handles, which are the same through any of the graphs that share their storage.
    /// - Parameter lhs: The first weak handle.
    /// - Parameter rhs: The second weak handle.
    /// - Returns: Whether both handles identify the same weak reference.
    public static func == (lhs: WeakAttribute<Value>, rhs: WeakAttribute<Value>) -> Bool {
        lhs.weakId == rhs.weakId && lhs.link.sharesStorage(with: rhs.link)
    }

    /// Hashes the handle identifier, which has that of the storage.
    /// - Parameter hasher: The hasher to update.
    public func hash(into hasher: inout Hasher) {
        hasher.combine(weakId)
    }
}

extension Attribute {
    /// Creates an indirect attribute that initially points to this attribute.
    /// - Parameter size: The logical value size used by the indirect node.
    /// - Returns: A typed handle to the new indirect attribute.
    public func createIndirect(size: Int = MemoryLayout<Value>.size) -> Attribute<Value> {
        let sg = Subgraph.current ?? graph.rootSubgraph
        var out: atg_attr_id_t = 0
        atgCheck(atg_attr_create_indirect(graph.handle, sg.id, id, size, &out))
        return Attribute(link: sg.link, id: out)
    }

    /// Creates a field projection at a raw byte offset without checking the source layout.
    ///
    /// The field may hold references. The projection keeps nothing of its own: it shows the field where it is, so what the
    /// source lets go of does not live on for it.
    /// - Parameter byteOffset: The byte offset of the projected member.
    /// - Parameter as: The projected member type.
    /// - Parameter policy: How the projected values are compared, or `nil` to compare them as the source does with that
    ///   part of its own value.
    /// - Returns: A typed attribute for the projected field.
    public func unsafeOffset<Member>(at byteOffset: Int,
                                     as _: Member.Type = Member.self,
                                     policy: ValuePolicy? = nil) -> Attribute<Member> {
        let sg = Subgraph.current ?? graph.rootSubgraph
        let memberTid = graph.typeID(for: Member.self)
        var out: atg_attr_id_t = 0
        let mode = policy?.cMode ?? ATG_COMPARE_AS_WHOLE
        atgCheck(atg_attr_create_offset(graph.handle, sg.id, id, memberTid, byteOffset, mode, &out))
        // All of an offset or of an indirect attribute is that attribute, which has its own subgraph.
        return Attribute<Member>(link: out == id ? link : sg.link, id: out)
    }

    /// Reinterprets this handle with another static value type without runtime validation.
    /// - Parameter to: The requested value type.
    /// - Returns: The same graph node as a differently typed handle.
    public func unsafeCast<T>(to _: T.Type) -> Attribute<T> {
        Attribute<T>(link: link, id: id)
    }
}
