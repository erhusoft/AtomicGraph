// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  GraphContext.swift
//  Created by erhusoft on 2026-12-13.

import CAtomicGraph
import Foundation

/// What a `Graph` is told of, and what it owns, apart from the other graphs that share its storage.
public final class GraphContext {
    /// The graph observed by this context. The context does not keep it alive.
    public var graph: Graph { link.graph }
    private let link: GraphLink
    /// Keeps the C graph alive until this context's C handle is destroyed.
    private let store: GraphStore
    let cCtx: OpaquePointer

    /// Creates and owns a shared context for a graph.
    /// - Parameter graph: The graph to observe. The C context is released when this object is deinitialized.
    public convenience init(graph: Graph) {
        self.init(GraphLink(graph), graph.store, shared: true)
    }

    /// Makes a context for a graph that shares `store`, or gives the one that the storage has from the start.
    init(_ link: GraphLink, _ store: GraphStore, shared: Bool) {
        var out: OpaquePointer?
        atgCheck(shared ? atg_context_create_shared(store.handle, &out) : atg_graph_get_context(store.handle, &out))
        self.link = link
        self.store = store
        self.cCtx = out!
    }

    deinit {
        atg_context_destroy(cCtx)
    }

    /// Its number, which only one that has not ended has.
    var id: UInt64 {
        var id: UInt64 = 0
        atgCheck(atg_context_get_counter(cCtx, ATG_COUNTER_CONTEXT_ID, &id))
        return id
    }

    /// Marks this context as needing a graph update.
    public func setNeedsUpdate() {
        atgCheck(atg_context_set_needs_update(cCtx))
    }

    /// User context pointer associated with this graph context.
    public var context: UnsafeRawPointer? = nil

    /// Registers an update callback on this context.
    ///
    /// It runs once for each time that `setNeedsUpdate()` is called, when a rule is read from outside of any update or a
    /// subgraph updates. Subgraphs that it invalidates go later, as in an update.
    /// - Parameter callback: Closure invoked when the context updates.
    public func setUpdateCallback(_ callback: @escaping () -> Void) {
        let box = Unmanaged.passRetained(UpdateCallbackBox(link, callback)).toOpaque()
        atgCheck(atg_context_set_update_callback(
            cCtx,
            { rawBox in
                guard let rawBox else { return }
                let box = Unmanaged<UpdateCallbackBox>.fromOpaque(rawBox).takeUnretainedValue()
                box.run()
            },
            box,
            { rawBox in
                guard let rawBox else { return }
                Unmanaged<UpdateCallbackBox>.fromOpaque(rawBox).release()
            }
        ))
    }

    /// Registers a callback for the changes that come to this context from another one of the same storage.
    ///
    /// It is told of the first one, and of no other until something is read from outside of any update. What it reads is not
    /// an input of the rule that runs, if any.
    /// - Parameter callback: Closure invoked with the attribute that changed.
    public func setInvalidationCallback(_ callback: @escaping (AnyAttribute) -> Void) {
        let box = Unmanaged.passRetained(InvalidationCallbackBox(callback)).toOpaque()
        atgCheck(atg_context_set_invalidation_callback(
            cCtx,
            { attrId, rawBox in
                guard let rawBox else { return }
                let box = Unmanaged<InvalidationCallbackBox>.fromOpaque(rawBox).takeUnretainedValue()
                Graph.withoutUpdate { box.body(AnyAttribute(rawValue: attrId)) }
            },
            box,
            { rawBox in
                guard let rawBox else { return }
                Unmanaged<InvalidationCallbackBox>.fromOpaque(rawBox).release()
            }
        ))
    }

    /// Invalidates this context and the subgraphs made through it. With the last context goes the whole graph.
    public func invalidate() {
        atgCheck(atg_context_invalidate(cCtx))
    }
}

private final class UpdateCallbackBox {
    private let link: GraphLink
    private let body: () -> Void

    init(_ link: GraphLink, _ body: @escaping () -> Void) {
        self.link = link
        self.body = body
    }

    func run() {
        Graph.withoutUpdate {
            guard let graph = link.graphIfAlive else { return body() }
            ThreadUpdate.asking(graph, body)
        }
    }
}

private final class InvalidationCallbackBox {
    let body: (AnyAttribute) -> Void
    init(_ body: @escaping (AnyAttribute) -> Void) { self.body = body }
}
