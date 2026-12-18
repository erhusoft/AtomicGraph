// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  GraphContext.swift
//  Created by erhusoft on 2026-12-13.

import CAtomicGraph
import Foundation

/// Observation and invalidation context over a `Graph`.
public final class GraphContext {
    /// The graph observed by this context. The context does not keep it alive.
    public var graph: Graph { link.graph }
    private let link: GraphLink
    /// Keeps the C graph alive until this context's C handle is destroyed.
    private let store: GraphStore
    let cCtx: OpaquePointer
    private let ownsCContext: Bool

    /// Creates and owns a shared context for a graph.
    /// - Parameter graph: The graph to observe. The C context is released when this object is deinitialized.
    public init(graph: Graph) {
        var out: OpaquePointer?
        atgCheck(atg_context_create_shared(graph.handle, &out))
        self.link = GraphLink(graph)
        self.store = graph.store
        self.cCtx = out!
        self.ownsCContext = true
    }

    deinit {
        if ownsCContext {
            atg_context_destroy(cCtx)
        }
    }

    /// Marks this context as needing a graph update.
    public func setNeedsUpdate() {
        atgCheck(atg_context_set_needs_update(cCtx))
    }

    /// User context pointer associated with this graph context.
    public var context: UnsafeRawPointer? = nil

    /// Registers an update callback on this context.
    /// - Parameter callback: Closure invoked when the context updates.
    public func setUpdateCallback(_ callback: @escaping () -> Void) {
        let box = Unmanaged.passRetained(UpdateCallbackBox(callback)).toOpaque()
        atgCheck(atg_context_set_update_callback(
            cCtx,
            { rawBox in
                guard let rawBox else { return }
                Unmanaged<UpdateCallbackBox>.fromOpaque(rawBox).takeUnretainedValue().body()
            },
            box,
            { rawBox in
                guard let rawBox else { return }
                Unmanaged<UpdateCallbackBox>.fromOpaque(rawBox).release()
            }
        ))
    }

    /// Registers an invalidation callback on this context for cross-context dirty propagation.
    /// - Parameter callback: Closure invoked with the invalidated attribute handle.
    public func setInvalidationCallback(_ callback: @escaping (AnyAttribute) -> Void) {
        let box = Unmanaged.passRetained(InvalidationCallbackBox(callback)).toOpaque()
        atgCheck(atg_context_set_invalidation_callback(
            cCtx,
            { attrId, rawBox in
                guard let rawBox else { return }
                Unmanaged<InvalidationCallbackBox>.fromOpaque(rawBox)
                    .takeUnretainedValue()
                    .body(AnyAttribute(rawValue: attrId))
            },
            box,
            { rawBox in
                guard let rawBox else { return }
                Unmanaged<InvalidationCallbackBox>.fromOpaque(rawBox).release()
            }
        ))
    }

    /// Invalidates this context and its associated work.
    public func invalidate() {
        atgCheck(atg_context_invalidate(cCtx))
    }
}

private final class UpdateCallbackBox {
    let body: () -> Void
    init(_ body: @escaping () -> Void) { self.body = body }
}

private final class InvalidationCallbackBox {
    let body: (AnyAttribute) -> Void
    init(_ body: @escaping (AnyAttribute) -> Void) { self.body = body }
}
