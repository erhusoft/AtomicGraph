// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  Trace.swift
//  Created by erhusoft on 2026-12-13.

import CAtomicGraph
import Foundation

/// C ABI trace callback table.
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
