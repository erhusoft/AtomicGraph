import CAtomicGraph
import Foundation

/// Typed rule execution context (`RuleContext<Value>`).
public struct RuleContext<Value> {
    public let graph: Graph
    public let attribute: Attribute<Value>
    let cCtx: OpaquePointer?

    init(graph: Graph, attribute: Attribute<Value>, cCtx: OpaquePointer? = nil) {
        self.graph = graph
        self.attribute = attribute
        self.cCtx = cCtx
    }

    public func changedValue<T>(of dep: Attribute<T>) -> (value: T, changed: Bool) {
        if let cCtx {
            let tid = graph.typeID(for: T.self)
            let buf = UnsafeMutablePointer<T>.allocate(capacity: 1)
            defer { buf.deallocate() }
            atgCheck(atg_eval_read(cCtx, dep.id, tid, buf))
            return (buf.move(), true)
        }
        return (dep.value, true)
    }

    public subscript<T>(_ dep: Attribute<T>) -> T {
        changedValue(of: dep).value
    }

    public var value: Value {
        get { attribute.value }
        nonmutating set {
            if let cCtx {
                withUnsafePointer(to: newValue) { ptr in
                    atgCheck(atg_eval_set_output(cCtx, ptr))
                }
            } else {
                attribute.value = newValue
            }
        }
    }
}

/// Type-erased rule context (`AnyRuleContext`).
public struct AnyRuleContext {
    public let graph: Graph
    public let attribute: AnyAttribute

    public init<Value>(attribute: Attribute<Value>) {
        self.graph = attribute.graph
        self.attribute = attribute.identifier
    }

    public func changedValue<T>(of dep: Attribute<T>) -> (value: T, changed: Bool) {
        (dep.value, true)
    }
}

extension Graph {
    public static func cancelUpdate() {
        guard let active = ActiveEvalContext.current else {
            preconditionFailure("cancelUpdate: no update is currently running")
        }
        atgCheck(atg_eval_cancel_update(active.cCtx))
    }

    public static var updateWasCancelled: Bool {
        guard let active = ActiveEvalContext.current else { return false }
        var cancelled = false
        atgCheck(atg_eval_was_cancelled(active.cCtx, &cancelled))
        return cancelled
    }

    @discardableResult
    public static func withoutUpdate<R>(_ body: () throws -> R) rethrows -> R {
        try body()
    }

    public func startProfiling() {
        atgCheck(atg_profile_start(handle))
    }

    public func stopProfiling() {
        atgCheck(atg_profile_stop(handle))
    }

    public func resetProfile() {
        atgCheck(atg_profile_reset(handle))
    }

    public enum CounterQueryType: UInt32, Sendable {
        case nodes = 0
        case transactions = 1
        case updates = 2
        case changes = 3
        case subgraphs = 9
        case createdSubgraphs = 10
        case mainThreadUpdates = 11
        case createdNodes = 12
        case edges = 14
        case invalidations = 15
    }

    public func counter(for query: CounterQueryType) -> UInt64 {
        var out: UInt64 = 0
        atgCheck(atg_graph_get_counter(handle, atg_counter_query_t(rawValue: query.rawValue), &out))
        return out
    }

    public var description: String {
        var s = atg_string_t(data: nil, len: 0)
        atgCheck(atg_graph_copy_description(handle, ATG_DESC_TEXT, &s))
        defer { atg_string_free(s) }
        return s.data.map { String(cString: $0) } ?? ""
    }

    public var dotDescription: String {
        var s = atg_string_t(data: nil, len: 0)
        atgCheck(atg_graph_copy_description(handle, ATG_DESC_DOT, &s))
        defer { atg_string_free(s) }
        return s.data.map { String(cString: $0) } ?? ""
    }

    public var jsonDescription: String {
        var s = atg_string_t(data: nil, len: 0)
        atgCheck(atg_graph_copy_description(handle, ATG_DESC_JSON, &s))
        defer { atg_string_free(s) }
        return s.data.map { String(cString: $0) } ?? ""
    }

    @discardableResult
    public func archiveJSON(name: String) -> Bool {
        name.withCString { cstr in
            atg_graph_archive_json(handle, cstr) == ATG_OK
        }
    }
}
