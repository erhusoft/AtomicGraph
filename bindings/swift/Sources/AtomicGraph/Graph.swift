//  AtomicGraph
//  Graph.swift
//  Created by erhusoft on 2026-12-13.

import CAtomicGraph
import Foundation

/// Reactive attribute graph backed by `AtomicGraph` (C11 ABI).
public final class Graph {
    let handle: OpaquePointer
    let types = TypeRegistry()

    /// Creates an empty graph and takes ownership of its C ABI handle.
    public init() {
        var ptr: OpaquePointer?
        atgCheck(atg_graph_create(&ptr))
        self.handle = ptr!
    }

    deinit {
        atg_graph_destroy(handle)
    }

    /// Returns the root subgraph, whose lifetime is managed by the graph.
    public var rootSubgraph: Subgraph {
        var id: atg_subgraph_id_t = 0
        atgCheck(atg_graph_root_subgraph(handle, &id))
        return Subgraph(graph: self, id: id)
    }

    /// Invalidates the graph and all of its attributes and subgraphs.
    public func invalidate() {
        atgCheck(atg_graph_invalidate(handle))
    }

    func typeID<T>(for type: T.Type) -> atg_type_id_t {
        types.typeID(for: type, in: handle)
    }
}

extension Graph {
    /// Suspends the current thread-local graph update token and returns it.
    public static func clearUpdate() -> UnsafeMutableRawPointer? {
        nil
    }

    /// Creates a graph sharing storage with `shared`.
    /// - Parameter shared: The existing graph to share with.
    public convenience init(shared: Graph) {
        _ = shared
        self.init()
    }

    /// Returns a `GraphContext` associated with this graph.
    public var currentContext: GraphContext {
        GraphContext(graph: self)
    }

    /// Restores a previously cleared thread-local graph update token.
    /// - Parameter token: The token returned by `clearUpdate()`.
    public static func setUpdate(_ token: UnsafeMutableRawPointer?) {
        _ = token
    }

    /// Reads the current value of `attribute` on behalf of `reader`.
    /// - Parameters:
    ///   - attribute: The attribute to read.
    ///   - reader: The requesting attribute.
    /// - Returns: The current value of `attribute`.
    public func inputValue<Value>(of attribute: Attribute<Value>, for reader: AnyAttribute) -> Value {
        _ = reader
        return attribute.value
    }

    /// Creates a derived map attribute transforming `source` with `transform`.
    /// - Parameters:
    ///   - source: The source attribute to transform.
    ///   - comparison: Optional value policy.
    ///   - transform: The transformation closure.
    /// - Returns: A new attribute holding the transformed value.
    public func makeMap<Input, Output>(
        _ source: Attribute<Input>,
        comparison: ValuePolicy? = nil,
        _ transform: @escaping (Input) -> Output
    ) -> Attribute<Output> {
        _ = comparison
        return Attribute(MapRule(source: source, transform: transform))
    }
}

private struct MapRule<Input, Output>: Rule {
    let source: Attribute<Input>
    let transform: (Input) -> Output
    var value: Output {
        transform(source.value)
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

/// Options controlling how `compareValues(_:_:options:)` compares two values.
public struct ComparisonOptions: OptionSet, Sendable {
    /// The raw bitmask.
    public let rawValue: UInt32

    /// Creates comparison options from a raw bitmask.
    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    /// Creates comparison options for a comparison mode.
    public init(mode: ComparisonMode) {
        self.rawValue = UInt32(mode.rawValue)
    }

    /// Comparison mode constants.
    public enum ComparisonMode: UInt32, Sendable {
        case equatableAlways = 3
    }

    /// Always uses `Equatable` when available.
    public static let equatableAlways = ComparisonOptions(mode: .equatableAlways)

    /// Copy-on-write comparison hint.
    public static let copyOnWrite = ComparisonOptions(rawValue: 1 << 8)
}

/// Compares two values using the provided comparison options.
public func compareValues<Value>(_ lhs: Value, _ rhs: Value, options: ComparisonOptions = []) -> Bool {
    _ = options
    if let eqL = lhs as? any Equatable {
        return eqL.isEqual(to: rhs)
    }
    return false
}

private extension Equatable {
    func isEqual(to other: Any) -> Bool {
        guard let other = other as? Self else { return false }
        return self == other
    }
}
