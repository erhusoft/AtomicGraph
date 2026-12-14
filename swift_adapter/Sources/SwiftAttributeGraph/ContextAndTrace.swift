import CAtomicGraph
import Foundation

/// Observation & invalidation context over a `Graph` (`AGGraphContext`).
public final class GraphContext {
    public let graph: Graph
    let cCtx: OpaquePointer
    private let ownsCContext: Bool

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

    public func setNeedsUpdate() {
        atgCheck(atg_context_set_needs_update(cCtx))
    }

    public func invalidate() {
        atgCheck(atg_context_invalidate(cCtx))
    }
}

extension Subgraph {
    public func update(flags: UInt8 = 0xFF) {
        atgCheck(atg_subgraph_update(graph.handle, id, flags))
    }

    public func isDirty(flags: UInt8 = 0xFF) -> Bool {
        var dirty = false
        atgCheck(atg_subgraph_is_dirty(graph.handle, id, flags, &dirty))
        return dirty
    }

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

    public func removeObserver(_ observerId: UInt64) {
        atgCheck(atg_subgraph_remove_observer(graph.handle, id, observerId))
    }
}

extension Attribute {
    public func setFlags(_ flags: UInt8, mask: UInt8 = 0xFF) {
        if mask == 0xFF {
            atgCheck(atg_attr_set_flags(graph.handle, id, flags))
        } else {
            let cur = self.flags
            atgCheck(atg_attr_set_flags(graph.handle, id, (cur & ~mask) | (flags & mask)))
        }
    }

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
