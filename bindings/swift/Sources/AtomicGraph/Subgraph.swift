// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  Subgraph.swift
//  Created by erhusoft on 2026-12-13.

import CAtomicGraph
import Foundation

/// Lifetime and invalidation container for attributes.
///
/// It goes on while somebody holds it: when the last handle to it goes, wherever it was come by, the subgraph ends as with
/// `invalidate()`. A parent does not hold its children. The root of a graph goes on with the graph.
public struct Subgraph: Hashable {
    /// What the copies of a handle share, which is one of those that hold the subgraph.
    private final class Holder {
        let link: GraphLink
        let id: atg_subgraph_id_t
        private let ref: OpaquePointer?

        init(_ link: GraphLink, _ id: atg_subgraph_id_t, _ ref: OpaquePointer?) {
            self.link = link
            self.id = id
            self.ref = ref
        }

        deinit {
            guard let ref else { return }
            // Those who are told may let go of the graph.
            withExtendedLifetime(link.graphIfAlive) { atgCheck(atg_subgraph_release(ref)) }
        }
    }

    private let holder: Holder

    /// The graph that owns this subgraph. The handle does not keep it alive.
    public var graph: Graph { link.graph }
    var link: GraphLink { holder.link }
    /// The subgraph identifier within `graph`.
    public var id: atg_subgraph_id_t { holder.id }

    /// What a thread keeps as its current subgraph.
    private final class Current {
        let subgraph: Subgraph
        init(_ subgraph: Subgraph) { self.subgraph = subgraph }
    }

    /// Keeps a `Current`, retained, which is let go of when the thread ends.
    private static let currentSlot = ThreadLocalPointer(holdsObjects: true)

    /// The subgraph used for attribute creation on the current thread; `apply(_:)` restores the previous value.
    public static var current: Subgraph? {
        get {
            guard let pointer = currentSlot.value else { return nil }
            return Unmanaged<Current>.fromOpaque(pointer).takeUnretainedValue().subgraph
        }
        set {
            let old = currentSlot.value
            currentSlot.value = newValue.map { Unmanaged.passRetained(Current($0)).toOpaque() }
            if let old { Unmanaged<Current>.fromOpaque(old).release() }
        }
    }

    /// Holds a subgraph that somebody else holds too.
    init(graph: Graph, id: atg_subgraph_id_t) {
        var ref: OpaquePointer?
        atgCheck(atg_subgraph_retain(graph.handle, id, &ref))
        holder = Holder(GraphLink(graph), id, ref)
    }

    /// The root of a graph, which nobody has to hold.
    init(root id: atg_subgraph_id_t, _ link: GraphLink) {
        holder = Holder(link, id, nil)
    }

    /// Creates a child of the graph root. It ends when nobody holds it any more, whether it has other parents or not.
    /// - Parameter graph: The graph that will own the new subgraph.
    public init(graph: Graph) {
        var out: atg_subgraph_id_t = 0
        atgCheck(atg_context_create_subgraph(graph.currentContext.cCtx, graph.rootSubgraph.id, &out))
        self.init(graph: graph, id: out)
    }

    /// Whether nobody has asked to invalidate this subgraph. The teardown may come later, when the update or the deferral
    /// under way ends.
    public var isValid: Bool {
        var valid = false
        guard let graph = link.graphIfAlive, atg_subgraph_is_valid(graph.handle, id, &valid) == ATG_OK else { return false }
        return valid
    }

    /// Invalidates this subgraph and the attributes it owns. Nothing is done if it is gone, with its graph or without it.
    public func invalidate() {
        guard let graph = link.graphIfAlive else { return }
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

    /// Checks whether `descendant` is reachable from this subgraph through child edges.
    /// - Parameter descendant: The possible descendant.
    /// - Returns: `false` when either subgraph was invalidated or they belong to different graphs.
    public func isAncestor(of descendant: Subgraph) -> Bool {
        guard let graph = link.graphIfAlive, link.sharesStorage(with: descendant.link) else { return false }
        var result = false
        if atg_subgraph_is_ancestor(graph.handle, id, descendant.id, &result) != ATG_OK { return false }
        return result
    }

    /// Runs a closure with this subgraph as the thread-local current subgraph.
    /// - Parameter body: The work to perform; attributes created inside it belong to this subgraph.
    /// - Returns: The value produced by `body`. The previous current subgraph is restored afterward.
    @discardableResult
    public func apply<Result>(_ body: () throws -> Result) rethrows -> Result {
        let prev = Subgraph.current
        Subgraph.current = isValid ? self : nil
        defer { Subgraph.current = prev }
        return try body()
    }

    /// Compares subgraphs, which are the same through any of the graphs that share their storage.
    /// - Parameter lhs: The first subgraph.
    /// - Parameter rhs: The second subgraph.
    /// - Returns: Whether both handles identify the same subgraph.
    public static func == (lhs: Subgraph, rhs: Subgraph) -> Bool {
        lhs.id == rhs.id && lhs.link.sharesStorage(with: rhs.link)
    }

    /// Hashes the subgraph identifier, which has that of the storage.
    /// - Parameter hasher: The hasher to update.
    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

extension Subgraph {
    /// Updates dirty attributes in this subgraph for the selected flags.
    /// - Parameter flags: The flag mask to process; `0xFF` selects all flags.
    public func update(flags: UInt8 = 0xFF) {
        atgCheck(atg_subgraph_update(graph.handle, id, flags))
    }

    /// Updates dirty attributes in this subgraph for the selected `AttributeFlags`.
    /// - Parameter flags: The `AttributeFlags` mask to process.
    public func update(flags: AttributeFlags) {
        update(flags: flags.rawValue)
    }

    /// Iterates attributes in this subgraph matching `flags`.
    /// - Parameters:
    ///   - flags: The `AttributeFlags` mask to filter.
    ///   - body: The closure invoked for each matching attribute.
    public func forEach(_ flags: AttributeFlags, _ body: (AnyAttribute) -> Void) {
        withoutActuallyEscaping(body) { escapableBody in
            let box = ForEachBox(escapableBody)
            withExtendedLifetime(box) {
                let raw = Unmanaged.passUnretained(box).toOpaque()
                atgCheck(atg_subgraph_for_each(
                    graph.handle,
                    id,
                    flags.rawValue,
                    { attrId, userCtx in
                        guard let userCtx else { return }
                        Unmanaged<ForEachBox>.fromOpaque(userCtx)
                            .takeUnretainedValue()
                            .body(AnyAttribute(rawValue: attrId))
                    },
                    raw
                ))
            }
        }
    }

    /// Checks whether this subgraph has pending work for a flag mask.
    /// - Parameter flags: The flag mask to inspect.
    /// - Returns: Whether matching work is dirty.
    public func isDirty(flags: UInt8 = 0xFF) -> Bool {
        var dirty = false
        atgCheck(atg_subgraph_is_dirty(graph.handle, id, flags, &dirty))
        return dirty
    }

    /// Checks whether this subgraph has pending work for `AttributeFlags`.
    /// - Parameter flags: The `AttributeFlags` mask to inspect.
    /// - Returns: Whether matching work is dirty.
    public func isDirty(flags: AttributeFlags) -> Bool {
        isDirty(flags: flags.rawValue)
    }

    /// Registers a callback for subgraph invalidation.
    /// - Parameter body: The callback retained until removal or subgraph destruction.
    /// - Returns: A token to pass to `removeObserver(_:)`.
    public func addObserver(_ body: @escaping () -> Void) -> UInt64 {
        let box = Unmanaged.passRetained(VoidCallbackBox(body)).toOpaque()
        var outId: UInt64 = 0
        atgCheck(atg_subgraph_add_observer(
            graph.handle,
            id,
            { rawBox in
                guard let rawBox else { return }
                Unmanaged<VoidCallbackBox>.fromOpaque(rawBox).takeUnretainedValue().body()
            },
            box,
            { rawBox in
                guard let rawBox else { return }
                Unmanaged<VoidCallbackBox>.fromOpaque(rawBox).release()
            },
            &outId
        ))
        return outId
    }

    /// Removes a previously registered subgraph observer.
    /// - Parameter observerId: The token returned by `addObserver(_:)`.
    public func removeObserver(_ observerId: UInt64) {
        atgCheck(atg_subgraph_remove_observer(graph.handle, id, observerId))
    }
}

private final class VoidCallbackBox {
    let body: () -> Void
    init(_ body: @escaping () -> Void) { self.body = body }
}

private final class ForEachBox {
    let body: (AnyAttribute) -> Void
    init(_ body: @escaping (AnyAttribute) -> Void) { self.body = body }
}
