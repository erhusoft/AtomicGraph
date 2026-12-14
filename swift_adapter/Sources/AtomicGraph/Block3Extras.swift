//  AtomicGraph
//  Block3Extras.swift
//  Created by erhusoft on 2026-12-13.

import CAtomicGraph
import Foundation

/// Typed rule execution context (`RuleContext<Value>`).
public struct RuleContext<Value> {
    /// The graph evaluating the rule.
    public let graph: Graph
    /// The attribute whose output this context updates.
    public let attribute: Attribute<Value>
    let cCtx: OpaquePointer?

    init(graph: Graph, attribute: Attribute<Value>, cCtx: OpaquePointer? = nil) {
        self.graph = graph
        self.attribute = attribute
        self.cCtx = cCtx
    }

    /// Reads a dependency; this compatibility API currently reports `changed` as true.
    /// - Parameter dep: The dependency attribute to read.
    /// - Returns: The dependency value and the change indicator.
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

    /// Reads a dependency through the rule context.
    /// - Parameter dep: The dependency attribute to read.
    /// - Returns: The dependency value.
    public subscript<T>(_ dep: Attribute<T>) -> T {
        changedValue(of: dep).value
    }

    /// Gets or sets the rule output; a setter inside evaluation writes through the active C context.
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
    /// The graph evaluating the rule.
    public let graph: Graph
    /// The attribute being evaluated, without a static value type.
    public let attribute: AnyAttribute

    /// Erases the type of an attribute for context operations.
    /// - Parameter attribute: The attribute whose graph and identifier this context stores.
    public init<Value>(attribute: Attribute<Value>) {
        self.graph = attribute.graph
        self.attribute = attribute.identifier
    }

    /// Reads a dependency; this compatibility API currently reports `changed` as true.
    /// - Parameter dep: The dependency attribute to read.
    /// - Returns: The dependency value and the change indicator.
    public func changedValue<T>(of dep: Attribute<T>) -> (value: T, changed: Bool) {
        (dep.value, true)
    }
}

extension Graph {
    /// Requests cooperative cancellation of the current graph evaluation. A running update is required.
    public static func cancelUpdate() {
        guard let active = ActiveEvalContext.current else {
            preconditionFailure("cancelUpdate: no update is currently running")
        }
        atgCheck(atg_eval_cancel_update(active.cCtx))
    }

    /// Whether the active evaluation has been cancelled; false outside an update.
    public static var updateWasCancelled: Bool {
        guard let active = ActiveEvalContext.current else { return false }
        var cancelled = false
        atgCheck(atg_eval_was_cancelled(active.cCtx, &cancelled))
        return cancelled
    }

    /// Runs a closure through the compatibility API without changing graph update state.
    /// - Parameter body: The work to execute.
    /// - Returns: The value produced by `body`.
    @discardableResult
    public static func withoutUpdate<R>(_ body: () throws -> R) rethrows -> R {
        try body()
    }

    /// Starts collecting profile data for this graph.
    public func startProfiling() {
        atgCheck(atg_profile_start(handle))
    }

    /// Stops collecting profile data for this graph.
    public func stopProfiling() {
        atgCheck(atg_profile_stop(handle))
    }

    /// Clears the graph profile counters.
    public func resetProfile() {
        atgCheck(atg_profile_reset(handle))
    }

    /// Available graph counter queries for `counter(for:)`.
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

    /// Reads a graph counter.
    /// - Parameter query: The counter to retrieve.
    /// - Returns: The current counter value.
    public func counter(for query: CounterQueryType) -> UInt64 {
        var out: UInt64 = 0
        atgCheck(atg_graph_get_counter(handle, atg_counter_query_t(rawValue: query.rawValue), &out))
        return out
    }

    /// A caller-owned text snapshot of the graph description.
    public var description: String {
        var s = atg_string_t(data: nil, len: 0)
        atgCheck(atg_graph_copy_description(handle, ATG_DESC_TEXT, &s))
        defer { atg_string_free(s) }
        return s.data.map { String(cString: $0) } ?? ""
    }

    /// A caller-owned Graphviz DOT snapshot of the graph.
    public var dotDescription: String {
        var s = atg_string_t(data: nil, len: 0)
        atgCheck(atg_graph_copy_description(handle, ATG_DESC_DOT, &s))
        defer { atg_string_free(s) }
        return s.data.map { String(cString: $0) } ?? ""
    }

    /// A caller-owned JSON snapshot of the graph description.
    public var jsonDescription: String {
        var s = atg_string_t(data: nil, len: 0)
        atgCheck(atg_graph_copy_description(handle, ATG_DESC_JSON, &s))
        defer { atg_string_free(s) }
        return s.data.map { String(cString: $0) } ?? ""
    }

    /// Writes a JSON archive of the graph.
    /// - Parameter name: The destination path passed to the C ABI.
    /// - Returns: Whether the archive was written successfully.
    @discardableResult
    public func archiveJSON(name: String) -> Bool {
        name.withCString { cstr in
            atg_graph_archive_json(handle, cstr) == ATG_OK
        }
    }
}
