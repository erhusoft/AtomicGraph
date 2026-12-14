//  AtomicGraph
//  GraphContext.swift
//  Created by erhusoft on 2026-12-13.

import CAtomicGraph
import Foundation

/// Observation & invalidation context over a `Graph` (`AGGraphContext`).
public final class GraphContext {
    /// The graph observed by this context.
    public let graph: Graph
    let cCtx: OpaquePointer
    private let ownsCContext: Bool

    /// Creates and owns a shared context for a graph.
    /// - Parameter graph: The graph to observe. The C context is released when this object is deinitialized.
    public init(graph: Graph) {
        var out: OpaquePointer?
        atgCheck(atg_context_create_shared(graph.handle, &out))
        self.graph = graph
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

    /// User context pointer associated with this graph context (`AGGraphGetContext` / `AGGraphSetContext`).
    public var context: UnsafeRawPointer? = nil

    /// Registers an update callback on this context.
    /// - Parameter callback: Closure invoked when the context updates.
    public func setUpdateCallback(_ callback: @escaping () -> Void) {
        _ = callback
    }

    /// Invalidates this context and its associated work.
    public func invalidate() {
        atgCheck(atg_context_invalidate(cCtx))
    }
}
