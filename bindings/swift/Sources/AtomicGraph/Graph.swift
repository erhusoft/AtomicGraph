// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  Graph.swift
//  Created by erhusoft on 2026-12-13.

import CAtomicGraph
import Foundation

private enum GraphRegistry {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var handlesByTag: [UInt16: OpaquePointer] = [:]

    static func register(tag: UInt16, handle: OpaquePointer) {
        lock.lock()
        handlesByTag[tag] = handle
        lock.unlock()
    }

    static func unregister(tag: UInt16) {
        lock.lock()
        handlesByTag.removeValue(forKey: tag)
        lock.unlock()
    }

    static func handle(forAttrId id: atg_attr_id_t) -> OpaquePointer? {
        let tag = UInt16(truncatingIfNeeded: id >> 32)
        guard tag != 0 else { return nil }
        lock.lock()
        let h = handlesByTag[tag]
        lock.unlock()
        return h
    }
}

/// Owns a C graph handle shared by a primary graph, its shared views and their contexts.
///
/// The handle is destroyed only when the last owner releases this store, so a C context is always destroyed
/// before its graph. Attribute and subgraph handles never retain the store, which keeps rules that read
/// attributes from forming reference cycles with their graph.
final class GraphStore {
    let handle: OpaquePointer
    let types = TypeRegistry()
    private let tag: UInt16
    private let lock = NSLock()
    /// Live `Graph` objects backed by this store, primary first; never retained.
    private var graphs: [WeakGraph] = []

    init() {
        var ptr: OpaquePointer?
        atgCheck(atg_graph_create(&ptr))
        let h = ptr!
        var rootId: atg_subgraph_id_t = 0
        atgCheck(atg_graph_root_subgraph(h, &rootId))
        handle = h
        tag = UInt16(truncatingIfNeeded: rootId >> 32)
        GraphRegistry.register(tag: tag, handle: h)
    }

    deinit {
        GraphRegistry.unregister(tag: tag)
        atg_graph_destroy(handle)
    }

    func register(_ graph: Graph) {
        lock.lock()
        graphs.removeAll { $0.object == nil }
        graphs.append(WeakGraph(graph))
        lock.unlock()
    }

    /// Any live `Graph` backed by this store, preferring the earliest registered one.
    var anyLiveGraph: Graph? {
        lock.lock()
        defer { lock.unlock() }
        for entry in graphs {
            if let graph = entry.object { return graph }
        }
        return nil
    }
}

private struct WeakGraph {
    weak var object: Graph?
    init(_ graph: Graph) { object = graph }
}

/// Non-owning link from a handle to the graph it was created in.
///
/// When that graph is a released `Graph(shared:)` view, the link resolves to another live graph that shares its
/// storage. Handles compare and hash by the original graph's identity, which stays valid after it is released.
///
/// Handles are copied all the time, and copying a weak reference is slow: all those of a graph share an object that
/// has them.
struct GraphLink {
    final class Target {
        fileprivate(set) weak var object: Graph?
        fileprivate weak var store: GraphStore?
    }

    private let target: Target

    init(_ graph: Graph) {
        target = graph.linkTarget
    }

    var identity: ObjectIdentifier { ObjectIdentifier(target) }

    /// The linked graph or another live graph sharing its storage, or `nil` once all of them were released.
    var graphIfAlive: Graph? { target.object ?? target.store?.anyLiveGraph }

    /// The linked graph; using a handle after every graph sharing its storage was released stops the program.
    var graph: Graph {
        guard let graph = graphIfAlive else {
            preconditionFailure("AtomicGraph: handle used after its Graph was released")
        }
        return graph
    }
}

/// Reactive attribute graph backed by `AtomicGraph` (C11 ABI).
///
/// Attribute, weak attribute, indirect and subgraph handles do not keep their graph alive:
/// keep a strong reference to the `Graph` for as long as its handles are used.
public final class Graph {
    let store: GraphStore
    private let sharedParent: Graph?
    /// What the handles to this graph point at.
    let linkTarget = GraphLink.Target()
    /// Contexts of rules that ended, for the next ones.
    var spareContexts: [ActiveEvalContext] = []

    var handle: OpaquePointer { store.handle }
    var types: TypeRegistry { store.types }
    var isSharedView: Bool { sharedParent != nil }

    /// Creates an empty graph and takes ownership of its C ABI handle.
    public init() {
        self.store = GraphStore()
        self.sharedParent = nil
        linkTarget.object = self
        linkTarget.store = store
        store.register(self)
    }

    /// Creates a graph sharing storage with `shared`.
    /// - Parameter shared: The existing graph to share with.
    public init(shared: Graph) {
        self.sharedParent = shared
        self.store = shared.store
        linkTarget.object = self
        linkTarget.store = store
        store.register(self)
    }

    static func handle(forAttrId id: atg_attr_id_t) -> OpaquePointer? {
        GraphRegistry.handle(forAttrId: id)
    }

    /// Returns the root subgraph, whose lifetime is managed by the graph.
    public var rootSubgraph: Subgraph {
        var id: atg_subgraph_id_t = 0
        atgCheck(atg_graph_root_subgraph(handle, &id))
        return Subgraph(graph: self, id: id)
    }

    /// Returns the `GraphContext` associated with this graph.
    public private(set) lazy var currentContext: GraphContext = GraphContext(graph: self)

    /// Invalidates the graph and all of its attributes and subgraphs.
    public func invalidate() {
        if sharedParent != nil {
            currentContext.invalidate()
        } else {
            atgCheck(atg_graph_invalidate(handle))
        }
    }

    func typeID<T>(for type: T.Type) -> atg_type_id_t {
        types.typeID(for: type, in: handle)
    }
}

private final class SavedUpdateToken {
    let activeEval: ActiveEvalContext?
    let cToken: atg_update_token_t?

    init(activeEval: ActiveEvalContext?, cToken: atg_update_token_t?) {
        self.activeEval = activeEval
        self.cToken = cToken
    }
}

extension Graph {
    /// Whether a rule is being computed in this thread.
    public static var isUpdating: Bool { ActiveEvalContext.current != nil }

    /// The value of `dep` and whether it changed since the rule being computed in this thread last ran, or `nil` when none
    /// is.
    public static func changedValue<T>(of dep: Attribute<T>) -> (value: T, changed: Bool)? {
        ActiveEvalContext.current.map { active in
            active.graph.changedInputValue(of: dep, for: AnyAttribute(rawValue: active.selfId))
        }
    }

    /// How many times the rule being computed in this thread read an attribute, or was told of something else that it
    /// depends on, or `nil` when none is. What is worked out without it going up depends only on what was at hand, and may
    /// be kept from one time to another.
    public static var readCount: Int? { ActiveEvalContext.current?.reads }

    /// Counts what the rule being computed in this thread read elsewhere as one of its reads.
    public static func noteRead() { ActiveEvalContext.current?.reads &+= 1 }

    /// Suspends the current thread-local graph update token and returns it.
    ///
    /// What is read meanwhile is not an input of the rule being computed. Its update has not ended, though: invalidated
    /// subgraphs and update callbacks wait for it, and cancelling an update that starts meanwhile cancels it too.
    public static func clearUpdate() -> UnsafeMutableRawPointer? {
        guard let active = ActiveEvalContext.current else { return nil }
        // Nothing tells what is read from here on.
        active.reads &+= 1
        var cTok = atg_update_token_t(updating: false, evaluating: 0)
        atgCheck(atg_graph_clear_update(active.graph.handle, &cTok))
        ActiveEvalContext.clearCurrent()
        let saved = SavedUpdateToken(activeEval: active, cToken: cTok)
        return Unmanaged.passRetained(saved).toOpaque()
    }

    /// Restores a previously cleared thread-local graph update token.
    /// - Parameter token: The token returned by `clearUpdate()`.
    public static func setUpdate(_ token: UnsafeMutableRawPointer?) {
        guard let token else { return }
        let saved = Unmanaged<SavedUpdateToken>.fromOpaque(token).takeRetainedValue()
        if let active = saved.activeEval {
            if let cTok = saved.cToken {
                atgCheck(atg_graph_set_update(active.graph.handle, cTok))
            }
            ActiveEvalContext.restoreCurrent(active)
        }
    }

    /// Reads the current value of `attribute` on behalf of `reader`, which depends on it from then on.
    ///
    /// It is for what `reader` hands out to be used later, when it is not its rule that runs: if `attribute` changes,
    /// `reader` gets out of date. The rule that is running, if any, does not depend on `attribute`. If the rule of `reader`
    /// does not read `attribute` itself, it depends on it until it has run once more.
    /// - Parameters:
    ///   - attribute: The attribute to read.
    ///   - reader: The attribute that depends on it, which cannot be an indirect nor an offset.
    /// - Returns: The current value of `attribute`.
    public func inputValue<Value>(of attribute: Attribute<Value>, for reader: AnyAttribute) -> Value {
        changedInputValue(of: attribute, for: reader).value
    }

    /// Reads `attribute` on behalf of `reader`, and says whether it has changed since the rule of `reader` last ran.
    func changedInputValue<Value>(of attribute: Attribute<Value>, for reader: AnyAttribute) -> (value: Value, changed: Bool) {
        Self.noteRead()
        let type = typeID(for: Value.self)
        var changed = false
        return withUnsafeTemporaryAllocation(of: Value.self, capacity: 1) { buffer in
            let value = buffer.baseAddress!
            atgCheck(atg_attr_get_input_value(handle, reader.rawValue, attribute.id, type, value, &changed))
            return (value.move(), changed)
        }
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

    /// Runs a closure without an active graph update context, as `clearUpdate()` does.
    /// - Parameter body: The work to execute.
    /// - Returns: The value produced by `body`.
    @discardableResult
    public static func withoutUpdate<R>(_ body: () throws -> R) rethrows -> R {
        let token = clearUpdate()
        defer { setUpdate(token) }
        return try body()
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
        atgCheck(atg_graph_get_counter(handle, atg_counter_query_t(rawValue: .init(query.rawValue)), &out))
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
        self.rawValue = mode.rawValue
    }

    /// Always uses `Equatable` when available.
    public static let equatableAlways = ComparisonOptions(mode: .equatableAlways)

    /// Copy-on-write comparison hint.
    public static let copyOnWrite = ComparisonOptions(rawValue: 1 << 8)

    /// Applies the mode from the first request instead of comparing that one by bytes.
    public static let fetchLayoutsSynchronously = ComparisonOptions(rawValue: 1 << 9)
}

/// Process-wide record of the type and mode pairs that already made their first `compareValues` request.
private enum ComparisonCache {
    private struct Key: Hashable {
        let type: ObjectIdentifier
        let mode: UInt32
    }

    private static let lock = NSLock()
    private nonisolated(unsafe) static var requested: Set<Key> = []

    /// Records a request and returns whether it was the first one for this type and mode.
    static func isFirstRequest(_ type: Any.Type, mode: UInt32) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return requested.insert(Key(type: ObjectIdentifier(type), mode: mode)).inserted
    }
}

/// Compares two values using the mode in the low byte of `options`.
///
/// The first request for a type and mode compares bytes unless `options` contains `.fetchLayoutsSynchronously`.
/// Later requests use `==` for an `Equatable` type, except for POD types below `.equatableAlways`, which keep
/// comparing bytes, as do types that are not `Equatable`. A bitwise or unknown mode always compares bytes.
public func compareValues<Value>(_ lhs: Value, _ rhs: Value, options: ComparisonOptions = .equatableAlways) -> Bool {
    let mode = options.rawValue & 0xFF
    guard mode != ComparisonMode.bitwise.rawValue, mode <= ComparisonMode.equatableAlways.rawValue else {
        return bytesEqual(lhs, rhs)
    }
    let first = ComparisonCache.isFirstRequest(Value.self, mode: mode)
    if first && !options.contains(.fetchLayoutsSynchronously) {
        return bytesEqual(lhs, rhs)
    }
    if _isPOD(Value.self) && mode < ComparisonMode.equatableAlways.rawValue {
        return bytesEqual(lhs, rhs)
    }
    guard let type = Value.self as? any Equatable.Type else {
        return bytesEqual(lhs, rhs)
    }
    func equal<E: Equatable>(_: E.Type) -> Bool {
        withUnsafePointer(to: lhs) { l in
            withUnsafePointer(to: rhs) { r in
                UnsafeRawPointer(l).assumingMemoryBound(to: E.self).pointee
                    == UnsafeRawPointer(r).assumingMemoryBound(to: E.self).pointee
            }
        }
    }
    return _openExistential(type, do: equal)
}

private func bytesEqual<Value>(_ lhs: Value, _ rhs: Value) -> Bool {
    withUnsafeBytes(of: lhs) { l in
        withUnsafeBytes(of: rhs) { r in l.elementsEqual(r) }
    }
}
