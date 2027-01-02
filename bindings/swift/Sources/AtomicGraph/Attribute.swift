// SPDX-License-Identifier: Apache-2.0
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
    /// The graph that owns this attribute, which is that of its subgraph. The handle does not keep it alive.
    public var graph: Graph { link.graph }
    let link: GraphLink
    /// The attribute identifier within `graph`.
    public let id: atg_attr_id_t

    /// Returns this attribute as a type-erased handle.
    public var identifier: AnyAttribute { AnyAttribute(rawValue: id) }
    /// An alias for the type-erased `identifier`.
    public var erased: AnyAttribute { identifier }

    init(graph: Graph, id: atg_attr_id_t) {
        self.init(link: GraphLink(graph), id: id)
    }

    init(link: GraphLink, id: atg_attr_id_t) {
        self.link = link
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
        self.link = sg.link
        self.id = out
    }

    /// Reads or writes the attribute's value.
    /// A read inside a rule records a dependency; a write updates the input and applies its comparison policy.
    public var value: Value {
        get {
            if let ctx = ActiveEvalContext.current {
                return ctx.read(self)
            }
            let graph = self.graph
            let tid = graph.typeID(for: Value.self)
            return withUnsafeTemporaryAllocation(of: Value.self, capacity: 1) { buffer in
                let value = buffer.baseAddress!
                atgCheck(atg_attr_get_value(graph.handle, id, tid, value))
                return value.move()
            }
        }
        nonmutating set {
            _ = write(newValue)
        }
    }

    /// The value, read as ``value`` reads it; but the rule that reads it does not bring it up to date before it runs. It is
    /// brought up to date when it is read, and the rule runs again whenever it was invalidated, even if its value ends up
    /// the same.
    public var unprefetchedValue: Value {
        if let ctx = ActiveEvalContext.current {
            return ctx.readUnprefetched(self)
        }
        return value
    }

    /// Reads the value outside any rule without tracking a dependency.
    public var wrappedValue: Value {
        get { value }
        nonmutating set { value = newValue }
    }

    /// The subgraph that the attribute was made in, whatever the current one is. If it is gone the program stops.
    public var subgraph: Subgraph {
        guard let owner = graph.ownerSubgraph(of: id) else {
            preconditionFailure("AtomicGraph: the subgraph of the attribute is gone")
        }
        return owner
    }

    /// Compares two handles, which are the same through any of the graphs that share their storage.
    /// - Parameter lhs: The first attribute handle.
    /// - Parameter rhs: The second attribute handle.
    /// - Returns: Whether both handles identify the same attribute.
    public static func == (lhs: Attribute<Value>, rhs: Attribute<Value>) -> Bool {
        lhs.id == rhs.id && lhs.link.sharesStorage(with: rhs.link)
    }

    /// Hashes the attribute identifier, which has that of the storage.
    /// - Parameter hasher: The hasher to update.
    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    /// Sets a new value on an input attribute and returns whether it changed.
    /// - Parameter newValue: The new value to store.
    /// - Returns: `true` if the value was updated, `false` if the comparison policy cut the write.
    @discardableResult
    public func setValue(_ newValue: Value) -> Bool {
        write(newValue)
    }

    private func write(_ newValue: Value) -> Bool {
        let graph = self.graph
        let tid = graph.typeID(for: Value.self)
        var changed = false
        withUnsafePointer(to: newValue) { ptr in
            atgCheck(atg_attr_set_value(graph.handle, id, tid, ptr, &changed))
        }
        return changed
    }

    /// Mutates the rule body of an attribute in place and optionally invalidates it.
    /// - Parameters:
    ///   - bodyType: The expected body type.
    ///   - invalidating: Whether to invalidate the attribute after mutation.
    ///   - body: The mutation closure.
    public func mutateBody<Body>(as bodyType: Body.Type, invalidating: Bool, _ body: (inout Body) -> Void) {
        atgCheck(atg_attr_begin_modify(graph.handle, id))
        RuleRecord.of(id, in: graph)?.mutate(as: bodyType, body)
        atgCheck(atg_attr_end_modify(graph.handle, id))
        if invalidating {
            atgCheck(atg_attr_invalidate_body(graph.handle, id))
        }
    }

    /// Invalidates the cached value of this attribute, so that its rule runs again. Of an input, those that read it do.
    public func invalidateValue() {
        atgCheck(atg_attr_invalidate_value(graph.handle, id))
    }

    /// Projects a property of the attribute's value via a key path.
    ///
    /// A stored property is shown where it is, as `unsafeOffset(at:as:)` does. Any other takes a rule.
    /// - Parameter keyPath: The key path to project.
    /// - Returns: A derived attribute with the projected property.
    public subscript<U>(keyPath keyPath: KeyPath<Value, U>) -> Attribute<U> {
        if let offset = MemoryLayout<Value>.offset(of: keyPath) { return unsafeOffset(at: offset) }
        let targetSubgraph = Subgraph.current ?? graph.rootSubgraph
        return targetSubgraph.apply {
            Attribute<U>(KeyPathRule(source: self, keyPath: keyPath))
        }
    }
}

private struct KeyPathRule<Root, Value>: Rule {
    let source: Attribute<Root>
    let keyPath: KeyPath<Root, Value>
    static var flags: Flags { [] }

    var value: Value { source.value[keyPath: keyPath] }
}

/// Bitmask of attribute flags used for subgraph updates and dirty checks.
public struct AttributeFlags: OptionSet, Sendable {
    /// The underlying 8-bit flag mask.
    public let rawValue: UInt8

    /// Creates an attribute flag mask from a raw byte.
    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    /// Selects all attribute flags (`0xFF`).
    public static let all = AttributeFlags(rawValue: 0xFF)
}

extension atg_attr_id_t {
    /// Returns the raw 64-bit attribute identifier.
    public var rawValue: UInt64 { self }
}

/// Identifier of a registered subgraph or attribute observer.
public typealias ObserverID = UInt64

extension WeakAttribute {
    /// Returns the underlying attribute identifier, or `0` if deallocated.
    public var id: atg_attr_id_t {
        attribute?.id ?? 0
    }
}

extension AnyAttribute {
    /// Reads or updates the attribute's `AttributeFlags`.
    public var flags: AttributeFlags {
        get {
            guard let handle = Graph.handle(forAttrId: rawValue) else {
                return AttributeFlags(rawValue: 0)
            }
            var out: UInt8 = 0
            atgCheck(atg_attr_get_flags(handle, rawValue, &out))
            return AttributeFlags(rawValue: out)
        }
        nonmutating set {
            guard let handle = Graph.handle(forAttrId: rawValue) else { return }
            atgCheck(atg_attr_set_flags(handle, rawValue, newValue.rawValue))
        }
    }
}

extension Attribute {
    /// Replaces the selected attribute flag bits.
    /// - Parameter flags: The new flag bits.
    /// - Parameter mask: The bits to replace; `0xFF` replaces all bits.
    public func setFlags(_ flags: UInt8, mask: UInt8 = 0xFF) {
        if mask == 0xFF {
            atgCheck(atg_attr_set_flags(graph.handle, id, flags))
        } else {
            let cur = self.flags
            atgCheck(atg_attr_set_flags(graph.handle, id, (cur & ~mask) | (flags & mask)))
        }
    }

    /// The current flag bits on this attribute.
    public var flags: UInt8 {
        var out: UInt8 = 0
        atgCheck(atg_attr_get_flags(graph.handle, id, &out))
        return out
    }
}
