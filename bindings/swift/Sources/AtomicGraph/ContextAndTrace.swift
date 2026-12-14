//  AtomicGraph
//  ContextAndTrace.swift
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

    /// Invalidates this context and its associated work.
    public func invalidate() {
        atgCheck(atg_context_invalidate(cCtx))
    }
}

extension Subgraph {
    /// Updates dirty attributes in this subgraph for the selected flags.
    /// - Parameter flags: The flag mask to process; `0xFF` selects all flags.
    public func update(flags: UInt8 = 0xFF) {
        atgCheck(atg_subgraph_update(graph.handle, id, flags))
    }

    /// Checks whether this subgraph has pending work for a flag mask.
    /// - Parameter flags: The flag mask to inspect.
    /// - Returns: Whether matching work is dirty.
    public func isDirty(flags: UInt8 = 0xFF) -> Bool {
        var dirty = false
        atgCheck(atg_subgraph_is_dirty(graph.handle, id, flags, &dirty))
        return dirty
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

private final class VoidCallbackBox {
    let body: () -> Void
    init(_ body: @escaping () -> Void) { self.body = body }
}

/// Native-compatible trace callback table (`AGTrace`).
public struct Trace {
    /// A callback invoked when the graph removes an edge; arguments are context, reader, and input identifiers.
    public var remove_edge: (@convention(c) (UnsafeMutableRawPointer?, UInt64, UInt64) -> Void)?
    /// A callback invoked when an indirect source changes; arguments are context, indirect, and source identifiers.
    public var set_source: (@convention(c) (UnsafeMutableRawPointer?, UInt64, UInt64) -> Void)?
    /// Creates an empty trace table with no callbacks.
    public init() {}
}

private final class TraceBox {
    let trace: Trace
    let context: UnsafeMutableRawPointer?
    init(trace: Trace, context: UnsafeMutableRawPointer?) {
        self.trace = trace
        self.context = context
    }
}

extension Graph {
    /// Registers a copy of a trace table with the graph.
    /// - Parameter trace: A pointer to the callbacks, copied during registration.
    /// - Parameter context: A caller-owned pointer passed unchanged to each callback; keep it valid while tracing.
    /// - Returns: The trace registration token.
    @discardableResult
    public func addTrace(_ trace: UnsafePointer<Trace>, context: UnsafeMutableRawPointer?) -> UInt64 {
        let box = Unmanaged.passRetained(TraceBox(trace: trace.pointee, context: context)).toOpaque()
        var outId: UInt64 = 0
        atgCheck(atg_trace_add(
            handle,
            { evPtr, rawBox in
                guard let evPtr, let rawBox else { return }
                let tb = Unmanaged<TraceBox>.fromOpaque(rawBox).takeUnretainedValue()
                let ev = evPtr.pointee
                if ev.kind == ATG_TRACE_REMOVE_EDGE {
                    tb.trace.remove_edge?(tb.context, ev.primary, ev.secondary)
                } else if ev.kind == ATG_TRACE_SET_SOURCE {
                    tb.trace.set_source?(tb.context, ev.primary, ev.secondary)
                }
            },
            box,
            { rawBox in
                guard let rawBox else { return }
                Unmanaged<TraceBox>.fromOpaque(rawBox).release()
            },
            ~UInt32(0),
            &outId
        ))
        return outId
    }
}
