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
    /// What tells this storage from any other, also once it is gone.
    let identity = Identity()
    /// The context that the storage has from the start, which is that of the first graph.
    let contextID: UInt64
    let rootID: atg_subgraph_id_t
    /// Live `Graph` objects backed by this store, primary first; never retained.
    private var graphs: [WeakGraph] = []

    init() {
        var ptr: OpaquePointer?
        atgCheck(atg_graph_create(&ptr))
        let h = ptr!
        var rootId: atg_subgraph_id_t = 0
        atgCheck(atg_graph_root_subgraph(h, &rootId))
        var context: UInt64 = 0
        atgCheck(atg_graph_get_counter(h, ATG_COUNTER_CONTEXT_ID, &context))
        handle = h
        contextID = context
        self.rootID = rootId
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

    final class Identity {}

    /// The live `Graph` that has a context, if any.
    func graph(ofContext id: UInt64) -> Graph? {
        lock.lock()
        defer { lock.unlock() }
        for entry in graphs {
            if let graph = entry.object, graph.contextID == id { return graph }
        }
        return nil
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

/// Non-owning link from a handle to the graph of its subgraph.
///
/// When that graph is a released `Graph(shared:)` view, the link resolves to another live graph that shares its
/// storage. Two handles are the same if they have the same identifier in the same storage, however they were come by.
///
/// Handles are copied all the time, and copying a weak reference is slow: all those of a graph share an object that
/// has them.
struct GraphLink {
    final class Target {
        fileprivate(set) weak var object: Graph?
        fileprivate weak var store: GraphStore?
        /// It is kept, so that no other storage takes its place.
        fileprivate let storage: GraphStore.Identity

        init(_ store: GraphStore) {
            self.store = store
            storage = store.identity
        }
    }

    private let target: Target

    init(_ graph: Graph) {
        target = graph.linkTarget
    }

    fileprivate init(_ target: Target) {
        self.target = target
    }

    func sharesStorage(with other: GraphLink) -> Bool {
        target === other.target || target.storage === other.target.storage
    }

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
    /// What the handles to this graph point at.
    let linkTarget: GraphLink.Target
    /// The `GraphContext` of what is made through this graph, which it has from the start.
    public let currentContext: GraphContext
    let contextID: UInt64
    /// The root subgraph, whose lifetime is managed by the graph.
    public let rootSubgraph: Subgraph
    /// Whether it takes the place of one that nobody holds any more, for those who are told of its end.
    private let isLast: Bool
    /// Contexts of rules that ended, for the next ones.
    var spareContexts: [ActiveEvalContext] = []

    var handle: OpaquePointer { store.handle }
    var types: TypeRegistry { store.types }

    /// Creates an empty graph and takes ownership of its C ABI handle.
    public init() {
        self.store = GraphStore()
        isLast = false
        linkTarget = GraphLink.Target(store)
        rootSubgraph = Subgraph(root: store.rootID, GraphLink(linkTarget))
        currentContext = GraphContext(GraphLink(linkTarget), store, shared: false)
        contextID = store.contextID
        linkTarget.object = self
        store.register(self)
    }

    /// Creates a graph sharing storage with `shared`, which goes on when `shared` is invalidated.
    /// - Parameter shared: The existing graph to share with. The program stops if it has been invalidated.
    public init(shared: Graph) {
        // Only one that has not ended has a number.
        _ = shared.currentContext.id
        self.store = shared.store
        isLast = false
        linkTarget = GraphLink.Target(store)
        rootSubgraph = Subgraph(root: store.rootID, GraphLink(linkTarget))
        currentContext = GraphContext(GraphLink(linkTarget), store, shared: true)
        contextID = currentContext.id
        linkTarget.object = self
        store.register(self)
    }

    private init(insteadOf graph: Graph) {
        store = graph.store
        isLast = true
        linkTarget = graph.linkTarget
        rootSubgraph = graph.rootSubgraph
        currentContext = graph.currentContext
        contextID = graph.contextID
        linkTarget.object = self
        store.register(self)
    }

    /// It ends as with `invalidate()`. Those who are told may ask their handles for the graph, which cannot be this one any
    /// more: another one takes its place meanwhile.
    deinit {
        if !isLast { Graph(insteadOf: self).invalidate() }
    }

    static func handle(forAttrId id: atg_attr_id_t) -> OpaquePointer? {
        GraphRegistry.handle(forAttrId: id)
    }

    /// Invalidates the graph and all of its attributes and subgraphs. Those of the graphs that share its storage stay.
    public func invalidate() {
        currentContext.invalidate()
    }

    func typeID<T>(for type: T.Type) -> atg_type_id_t {
        types.typeID(for: type, in: handle)
    }

    /// The subgraph of an attribute of this storage, through the graph that it was made in, or `nil` if it is gone or nobody
    /// holds it any more.
    func ownerSubgraph(of attribute: atg_attr_id_t) -> Subgraph? {
        owner(of: attribute).map { $0.id == store.rootID ? $0.graph.rootSubgraph : Subgraph(graph: $0.graph, id: $0.id) }
    }

    /// The same, without holding the subgraph.
    func owner(of attribute: atg_attr_id_t) -> (graph: Graph, id: atg_subgraph_id_t)? {
        var id: atg_subgraph_id_t = 0
        var context: UInt64 = 0
        guard attribute != 0, atg_attr_get_owner_subgraph(handle, attribute, &id) == ATG_OK, id != 0,
              atg_subgraph_get_context_id(handle, id, &context) == ATG_OK else { return nil }
        return (context == contextID ? self : store.graph(ofContext: context) ?? self, id)
    }
}

private final class MainThreadWork {
    let graph: Graph
    let handler: (() -> Void) -> Void
    let body: () -> Void

    init(graph: Graph, handler: @escaping (() -> Void) -> Void, body: @escaping () -> Void) {
        self.graph = graph
        self.handler = handler
        self.body = body
    }

    static func from(_ raw: UnsafeMutableRawPointer) -> MainThreadWork {
        Unmanaged<MainThreadWork>.fromOpaque(raw).takeUnretainedValue()
    }

    func ask(_ work: () -> Void) {
        // A rule that waits for one of its reads is already known in this thread.
        if ActiveEvalContext.current?.graph === graph { return handler(work) }
        ThreadUpdate.asking(graph) { handler(work) }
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
        ActiveEvalContext.leaveAside(active)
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
    static var flags: Flags { [] }

    var value: Output {
        transform(source.value)
    }
}

extension Graph {
    /// Requests cooperative cancellation of the updates under way in this thread, of any graph.
    ///
    /// An update that was left aside by ``clearUpdate()``, or that waits for the handler of ``withMainThreadHandler(_:do:)``,
    /// is under way too. In an update callback there is nothing to cancel. Without any update the program stops.
    public static func cancelUpdate() {
        guard ThreadUpdate.cancelAll() else {
            preconditionFailure("cancelUpdate: no update is currently running")
        }
    }

    /// Whether the active evaluation has been cancelled, or that which waits for the handler of
    /// ``withMainThreadHandler(_:do:)``. It is false outside an update, and while it is left aside.
    public static var updateWasCancelled: Bool {
        var cancelled = false
        if let active = ActiveEvalContext.current {
            atgCheck(atg_eval_was_cancelled(active.cCtx, &cancelled))
        } else if let waiting = ThreadUpdate.last, !(waiting is ActiveEvalContext) {
            // In an update callback there is none to ask for.
            _ = atg_graph_update_was_cancelled(waiting.graph.handle, &cancelled)
        }
        return cancelled
    }

    /// Runs a closure with someone to ask for the main thread.
    ///
    /// The handler is called when a rule that needs the main thread is about to run, once for each read that has to run one
    /// of them. It has to call what it is given, in that thread, before it returns: the rest of what that read needs goes on
    /// there. See ``RuleFlags`` for which rules need it.
    /// - Parameters:
    ///   - handler: Called with the work to do in the main thread.
    ///   - body: The work to execute. What it invalidates ends when it has ended.
    public func withMainThreadHandler(_ handler: (() -> Void) -> Void, do body: () -> Void) {
        withoutActuallyEscaping(handler) { handler in
            withoutActuallyEscaping(body) { body in
                let work = MainThreadWork(graph: self, handler: handler, body: body)
                withExtendedLifetime(work) {
                    atgCheck(atg_graph_with_main_thread_handler(
                        handle,
                        { run, runContext, work in MainThreadWork.from(work!).ask { run!(runContext) } },
                        { MainThreadWork.from($0!).body() },
                        Unmanaged.passUnretained(work).toOpaque()))
                }
            }
        }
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

/// Compares two values using the mode in the low byte of `options`.
///
/// Structures, tuples, enums and what existentials hold are compared by their parts: each with its `==` when the mode
/// says so, objects by identity, and closures by what they captured. An array without an `==` is only as good as itself.
///
/// The first request for a type and mode in a program compares bytes unless `options` contains
/// `.fetchLayoutsSynchronously`. An unknown mode always does.
public func compareValues<Value>(_ lhs: Value, _ rhs: Value,
                                 options: ComparisonOptions = .equatableAlways) -> Bool {
    withUnsafePointer(to: lhs) { lhs in
        withUnsafePointer(to: rhs) { rhs in
            guard let mode = ComparisonMode(rawValue: options.rawValue & 0xFF) else {
                return memcmp(lhs, rhs, MemoryLayout<Value>.size) == 0
            }
            let isAtOnce = options.contains(.fetchLayoutsSynchronously) || ContentShape.areDescribedAtOnce
            return ContentEquality.areEqual(Value.self, lhs, rhs, mode: mode,
                                            reach: .init(isWide: false, isAtOnce: isAtOnce))
        }
    }
}
