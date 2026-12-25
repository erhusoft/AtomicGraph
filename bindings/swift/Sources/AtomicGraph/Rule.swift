// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  Rule.swift
//  Created by erhusoft on 2026-12-13.

import CAtomicGraph
import Foundation

/// The address of the running evaluation of each thread, or that of the one left aside, with its lowest bit set. Every read
/// of an attribute looks at it.
private enum ThreadSlot {
    #if canImport(Darwin) || canImport(Glibc)
    private static let key: pthread_key_t = {
        var key = pthread_key_t()
        guard pthread_key_create(&key, nil) == 0 else { preconditionFailure("AtomicGraph: no thread keys left") }
        return key
    }()

    static var object: UnsafeMutableRawPointer? {
        get { pthread_getspecific(key) }
        set { pthread_setspecific(key, newValue) }
    }
    #else
    private static let key = "AtomicGraph.ActiveEvalContext"

    static var object: UnsafeMutableRawPointer? {
        get { (Thread.current.threadDictionary[key] as? UInt).flatMap(UnsafeMutableRawPointer.init(bitPattern:)) }
        set { Thread.current.threadDictionary[key] = newValue.map { UInt(bitPattern: $0) } }
    }
    #endif
}

/// An update of a graph that is under way in a thread, whether a rule runs in it or not.
class ThreadUpdate {
    /// The graph being evaluated. Not retained: Foundation may autorelease this context after the thread-local
    /// lookup, and the graph is always alive while one of its rules runs.
    unowned let graph: Graph
    /// What was in the slot of the thread when it began. It is there again when it ends.
    fileprivate var outer: UnsafeMutableRawPointer?

    init(graph: Graph) { self.graph = graph }

    private static let asideBit: UInt = 1

    /// The slot for an update that is left aside: nothing that is read is for it.
    fileprivate static func aside(_ update: ThreadUpdate) -> UnsafeMutableRawPointer? {
        UnsafeMutableRawPointer(bitPattern: UInt(bitPattern: Unmanaged.passUnretained(update).toOpaque()) | asideBit)
    }

    @inline(__always) fileprivate static func isAside(_ slot: UnsafeMutableRawPointer) -> Bool {
        UInt(bitPattern: slot) & asideBit != 0
    }

    /// The last update that began in this thread and has not ended, be it left aside or not.
    static var last: ThreadUpdate? { at(ThreadSlot.object) }

    private static func at(_ slot: UnsafeMutableRawPointer?) -> ThreadUpdate? {
        slot.flatMap { UnsafeMutableRawPointer(bitPattern: UInt(bitPattern: $0) & ~asideBit) }
            .map { Unmanaged<ThreadUpdate>.fromOpaque($0).takeUnretainedValue() }
    }

    /// Runs what a graph calls in the middle of an update, and is no rule.
    static func asking<R>(_ graph: Graph, _ body: () -> R) -> R {
        let update = ThreadUpdate(graph: graph)
        update.outer = ThreadSlot.object
        ThreadSlot.object = aside(update)
        defer { ThreadSlot.object = update.outer }
        return withExtendedLifetime(update, body)
    }

    /// Cancels all the updates of this thread, of whatever graph.
    /// - Returns: Whether there was any.
    static func cancelAll() -> Bool {
        guard var update = last else { return false }
        atgCheck(atg_graph_cancel_update(update.graph.handle))
        while let next = at(update.outer) {
            // Each graph cancels all of its own.
            if next.graph.handle != update.graph.handle { atgCheck(atg_graph_cancel_update(next.graph.handle)) }
            update = next
        }
        return true
    }
}

final class ActiveEvalContext: ThreadUpdate {
    private(set) var cCtx: OpaquePointer
    private(set) var selfId: atg_attr_id_t = 0
    /// Whether the rule has given its output to the C context.
    var hasGivenOutput = false
    /// How many times the rule read something, as ``Graph/readCount`` tells it.
    var reads = 0

    init(graph: Graph, cCtx: OpaquePointer) {
        self.cCtx = cCtx
        super.init(graph: graph)
        begin(cCtx)
    }

    private func begin(_ cCtx: OpaquePointer) {
        self.cCtx = cCtx
        hasGivenOutput = false
        reads = 0
        atgCheck(atg_eval_self(cCtx, &selfId))
    }

    static var current: ActiveEvalContext? {
        guard let slot = ThreadSlot.object, !isAside(slot) else { return nil }
        return Unmanaged<ActiveEvalContext>.fromOpaque(slot).takeUnretainedValue()
    }

    /// Leaves aside the current context.
    /// - Parameter ctx: A context that `with` still keeps.
    static func leaveAside(_ ctx: ActiveEvalContext) {
        ThreadSlot.object = aside(ctx)
    }

    /// - Parameter ctx: A context that `with` still keeps.
    static func restoreCurrent(_ ctx: ActiveEvalContext) {
        ThreadSlot.object = Unmanaged.passUnretained(ctx).toOpaque()
    }

    static func with<R>(graph: Graph, cCtx: OpaquePointer, _ body: () -> R) -> R {
        // The slot does not keep the contexts: each is kept here for as long as it is in it.
        let prev = ThreadSlot.object
        // One for each rule under way is enough: a graph evaluates in one thread at a time.
        var context: ActiveEvalContext
        if let spare = graph.spareContexts.popLast() {
            context = spare
            context.begin(cCtx)
        } else {
            context = ActiveEvalContext(graph: graph, cCtx: cCtx)
        }
        context.outer = prev
        ThreadSlot.object = Unmanaged.passUnretained(context).toOpaque()
        defer {
            ThreadSlot.object = prev
            if isKnownUniquelyReferenced(&context) { graph.spareContexts.append(context) }
        }
        return withExtendedLifetime(context, body)
    }

    /// Whether an attribute is of another storage, which this rule can read but not depend on. The identifiers say it.
    @inline(__always) private func isForeign(_ id: atg_attr_id_t) -> Bool {
        (id ^ selfId) & 0xFFFF_0000_0000 != 0
    }

    private func readForeign<T>(_ attr: Attribute<T>) -> T {
        let token = Graph.clearUpdate()
        defer { Graph.setUpdate(token) }
        return attr.value
    }

    func read<T>(_ attr: Attribute<T>) -> T {
        reads &+= 1
        if isForeign(attr.id) { return readForeign(attr) }
        let tid = graph.typeID(for: T.self)
        return withUnsafeTemporaryAllocation(of: T.self, capacity: 1) { buffer in
            let value = buffer.baseAddress!
            atgCheck(atg_eval_read(cCtx, attr.id, tid, value))
            return value.move()
        }
    }
}

/// In which threads a rule can run.
public struct RuleFlags: OptionSet, Hashable, Sendable {
    /// The raw bits.
    public let rawValue: UInt32
    /// Creates flags from raw bits.
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    /// The rule needs the main thread, and its value may have references to what is only for it.
    public static let mainThread = RuleFlags(rawValue: 1 << 3)
    /// The value is as good in any thread, whatever it is made of.
    public static let asyncThread = RuleFlags(rawValue: 1 << 5)

    fileprivate var threads: UInt32 {
        UInt32(contains(.mainThread) ? ATG_RULE_MAIN_THREAD.rawValue : ATG_RULE_ANY_THREAD.rawValue)
            | UInt32(contains(.asyncThread) ? ATG_RULE_ASYNC.rawValue : 0)
    }
}

/// Synchronous pure rule whose `value` is recomputed when its dependencies change.
public protocol Rule {
    typealias Flags = RuleFlags
    /// The value type produced by this rule.
    associatedtype Value
    /// What to go on with if the rule needs itself before it has a value, or if the update is cancelled before its first
    /// run. By default there is nothing, and the rule runs.
    static var initialValue: Value? { get }
    /// In which threads the rule can run. By default it needs the main thread, which matters to who intercepts the updates.
    static var flags: Flags { get }
    /// Computes the rule output; attribute reads inside it register dependencies.
    var value: Value { get }
}

extension Rule {
    public static var initialValue: Value? { nil }
    public static var flags: Flags { .mainThread }
}

/// Synchronous stateful rule that updates its own output via `RuleContext`.
public protocol StatefulRule {
    typealias Flags = RuleFlags
    /// The value type produced by this rule.
    associatedtype Value
    /// What to go on with if the rule needs itself before it has a value, or if the update is cancelled before its first
    /// run. By default there is nothing, and the rule runs.
    static var initialValue: Value? { get }
    /// In which threads the rule can run. By default it needs the main thread, which matters to who intercepts the updates.
    static var flags: Flags { get }
    /// Updates the stateful rule output during graph evaluation.
    mutating func updateValue()
}

extension StatefulRule {
    public static var initialValue: Value? { nil }
    public static var flags: Flags { .mainThread }
}

extension Attribute {
    /// Creates a stateful rule attribute in `Subgraph.current`.
    /// - Parameter rule: The stateful rule whose output type matches `Value`.
    public init<R: StatefulRule>(_ rule: R) where R.Value == Value {
        guard let sg = Subgraph.current else {
            preconditionFailure("attempting to create attribute with no subgraph")
        }
        self = sg.graph.makeAttribute(StatefulRuleRecord(rule, in: sg.graph), in: sg, policy: .viewValue)
    }
}

/// What the graph has of the rule of an attribute, for as long as its node lives.
///
/// There is one for each attribute with a rule: what it needs is inside, not in other objects.
class RuleRecord {
    /// A shared graph can go before the rules made in it. Those rules run in another one with the same storage.
    fileprivate let link: GraphLink

    fileprivate init(in graph: Graph) { link = GraphLink(graph) }

    /// Runs the rule, which gives its output to the C context.
    fileprivate func run(_ cCtx: OpaquePointer, in graph: Graph) {}

    /// Writes in `out` what to go on with in a cycle, if the rule has it.
    fileprivate func giveInitialValue(to out: UnsafeMutableRawPointer) -> Bool { false }
    /// In which threads the rule can run.
    var flags: RuleFlags { .mainThread }
    /// What the rule takes by itself, which tells the engine the page of its attribute.
    fileprivate var layout: (size: Int, alignment: Int) { (16, 8) }

    /// Goes on with a rule that can wait for its inputs.
    fileprivate func resume(_ cCtx: OpaquePointer, in graph: Graph) -> atg_rule_step_t { .finished }

    func mutate<Body>(as bodyType: Body.Type, _ body: (inout Body) -> Void) {}

    /// The rule of attribute `id`, or null if it is dead or has none.
    static func of(_ id: atg_attr_id_t, in graph: Graph) -> RuleRecord? {
        var context: UnsafeMutableRawPointer?
        atgCheck(atg_attr_get_rule_ctx(graph.handle, id, &context))
        return context.map { Unmanaged<RuleRecord>.fromOpaque($0).takeUnretainedValue() }
    }

    /// Runs `body` with the rule of a C context, which may end while it runs, and a living graph.
    fileprivate static func with<Result>(_ context: UnsafeMutableRawPointer,
                                         _ body: (RuleRecord, Graph) -> Result) -> Result? {
        let record = Unmanaged<RuleRecord>.fromOpaque(context).takeUnretainedValue()
        return withExtendedLifetime(record) { record.link.graphIfAlive.map { body(record, $0) } }
    }

    fileprivate static func release(_ context: UnsafeMutableRawPointer?) {
        guard let context else { return }
        Unmanaged<RuleRecord>.fromOpaque(context).release()
    }
}

private final class PlainRuleRecord<R: Rule>: RuleRecord {
    var rule: R

    init(_ rule: R, in graph: Graph) {
        self.rule = rule
        super.init(in: graph)
    }

    override func run(_ cCtx: OpaquePointer, in graph: Graph) {
        giveOutput(rule.value, to: cCtx)
    }

    override func giveInitialValue(to out: UnsafeMutableRawPointer) -> Bool { give(R.initialValue, to: out) }

    override var flags: RuleFlags { R.flags }
    override var layout: (size: Int, alignment: Int) { (MemoryLayout<R>.size, MemoryLayout<R>.alignment) }

    override func mutate<Body>(as bodyType: Body.Type, _ body: (inout Body) -> Void) {
        AtomicGraph.mutate(&rule, as: bodyType, body)
    }
}

private final class StatefulRuleRecord<R: StatefulRule>: RuleRecord {
    /// In a cycle the rule runs again before it ends, and both runs change this same one.
    @exclusivity(unchecked) var rule: R

    init(_ rule: R, in graph: Graph) {
        self.rule = rule
        super.init(in: graph)
    }

    override func run(_ cCtx: OpaquePointer, in graph: Graph) {
        rule.updateValue()
        // One that gives nothing keeps what there was. If there was nothing, to ask for it stops the program.
        if ActiveEvalContext.current?.hasGivenOutput != true, !rule.hasValue { giveOutput(rule.value, to: cCtx) }
    }

    override func giveInitialValue(to out: UnsafeMutableRawPointer) -> Bool { give(R.initialValue, to: out) }

    override var flags: RuleFlags { R.flags }
    override var layout: (size: Int, alignment: Int) { (MemoryLayout<R>.size, MemoryLayout<R>.alignment) }

    override func mutate<Body>(as bodyType: Body.Type, _ body: (inout Body) -> Void) {
        AtomicGraph.mutate(&rule, as: bodyType, body)
    }
}

/// Gives the engine a value made in the place it is taken from, so it is never copied.
@inline(__always)
private func giveOutput<Value>(_ value: @autoclosure () -> Value, to cCtx: OpaquePointer) {
    withUnsafeTemporaryAllocation(of: Value.self, capacity: 1) { buffer in
        let out = buffer.baseAddress!
        out.initialize(to: value())
        atgCheck(atg_eval_move_output(cCtx, out))
    }
}

/// Writes a value, if there is one, where there was nothing.
private func give<Value>(_ value: Value?, to out: UnsafeMutableRawPointer) -> Bool {
    guard let value else { return false }
    out.initializeMemory(as: Value.self, to: value)
    return true
}

/// Mutates a rule if it is a `Body`.
private func mutate<R, Body>(_ rule: inout R, as _: Body.Type, _ body: (inout Body) -> Void) {
    guard var typed = rule as? Body else { return }
    body(&typed)
    if let updated = typed as? R { rule = updated }
}

extension StatefulRule {
    /// The active rule evaluation context during `updateValue()`.
    public var context: RuleContext<Value> {
        guard let active = ActiveEvalContext.current else {
            fatalError("StatefulRule.context accessed outside active evaluation")
        }
        return RuleContext<Value>(
            graph: active.graph,
            attribute: Attribute<Value>(graph: active.graph, id: active.selfId)
        )
    }

    /// Whether the stateful rule currently has a stored output value.
    public var hasValue: Bool {
        guard let active = ActiveEvalContext.current else { return false }
        guard active.selfId != 0 else { return false }
        var hasVal = false
        atgCheck(atg_attr_has_value(active.graph.handle, active.selfId, &hasVal))
        return hasVal
    }

    /// Gets or sets the stateful rule output value during `updateValue()`.
    public var value: Value {
        get { context.value }
        nonmutating set { context.value = newValue }
    }
}

/// Result of polling a dependency inside a `ResumableRule`.
public enum ReadResult<Value> {
    /// The dependency is not ready; resume the rule after it is evaluated.
    case pending
    /// The dependency has a value that can be consumed now.
    case ready(Value)
}

/// Step returned by `ResumableRule.resume(_:)`.
public enum RuleStep {
    /// The resumable rule has completed its current evaluation.
    case finished
    /// The rule must wait for the identified dependency before resuming.
    case needsInput(AnyAttribute)
}

/// Iterative rule that yields `.needsInput` instead of recursing on the native stack.
public protocol ResumableRule {
    /// The value type produced by this rule.
    associatedtype Value
    /// Advances evaluation until it finishes or requests a dependency.
    /// - Parameter context: The context used to poll inputs and write the output.
    /// - Returns: The next step for the graph scheduler.
    mutating func resume(_ context: inout ResumableRuleContext<Value>) -> RuleStep
}

/// Execution context passed to `ResumableRule.resume(_:)`.
public struct ResumableRuleContext<Value> {
    private let graph: Graph
    private let cCtx: OpaquePointer
    private let tid: atg_type_id_t

    init(graph: Graph, cCtx: OpaquePointer, tid: atg_type_id_t) {
        self.graph = graph
        self.cCtx = cCtx
        self.tid = tid
    }

    /// Polls an attribute and records it as a dependency when available.
    /// - Parameter attribute: The dependency to read.
    /// - Returns: The value when ready, or `.pending` when evaluation must yield.
    public func poll<T>(_ attribute: Attribute<T>) -> ReadResult<T> {
        let depTid = graph.typeID(for: T.self)
        let buf = UnsafeMutablePointer<T>.allocate(capacity: 1)
        var ready = false
        atgCheck(atg_eval_poll(cCtx, attribute.id, depTid, buf, &ready))
        if ready {
            let val = buf.move()
            buf.deallocate()
            return .ready(val)
        }
        buf.deallocate()
        return .pending
    }

    /// Sets the rule output; reading this property is unsupported.
    public var value: Value {
        get {
            preconditionFailure("ResumableRuleContext.value getter requires a previously set value")
        }
        nonmutating set {
            withUnsafePointer(to: newValue) { ptr in
                atgCheck(atg_eval_set_output(cCtx, ptr))
            }
        }
    }
}

private final class ResumableRuleRecord<R: ResumableRule>: RuleRecord {
    var rule: R

    init(_ rule: R, in graph: Graph) {
        self.rule = rule
        super.init(in: graph)
    }

    override func resume(_ cCtx: OpaquePointer, in graph: Graph) -> atg_rule_step_t {
        var context = ResumableRuleContext<R.Value>(graph: graph, cCtx: cCtx, tid: graph.typeID(for: R.Value.self))
        switch rule.resume(&context) {
        case .finished: return .finished
        case .needsInput(let attribute): return atg_rule_step_t(kind: ATG_RULE_STEP_NEEDS_INPUT, input: attribute.rawValue)
        }
    }
}

extension atg_rule_step_t {
    fileprivate static var finished: atg_rule_step_t { atg_rule_step_t(kind: ATG_RULE_STEP_FINISHED, input: 0) }
}

extension Graph {
    /// Creates a lazy rule from a closure in the current subgraph or graph root.
    /// - Parameter body: The closure that computes the output and reads dependencies.
    /// - Parameter policy: The output comparison policy used for propagation cuts.
    /// - Returns: An attribute representing the rule output.
    public func makeRule<Value>(_ body: @escaping () -> Value,
                                policy: ValuePolicy = .viewValue) -> Attribute<Value> {
        makeRule(ClosureRule(body: body), policy: policy)
    }

    /// Creates a lazy rule from a `Rule` value in the current subgraph or graph root.
    /// - Parameter rule: The rule whose `value` computes the output.
    /// - Parameter policy: The output comparison policy used for propagation cuts.
    /// - Returns: An attribute representing the rule output.
    public func makeRule<R: Rule>(_ rule: R,
                                  policy: ValuePolicy = .viewValue) -> Attribute<R.Value> {
        let subgraph = Subgraph.current ?? rootSubgraph
        return makeAttribute(PlainRuleRecord(rule, in: subgraph.graph), in: subgraph, policy: policy)
    }

    fileprivate func makeAttribute<Value>(_ record: RuleRecord, in subgraph: Subgraph,
                                          policy: ValuePolicy) -> Attribute<Value> {
        var desc = atg_rule_desc_t(
            struct_size: UInt32(MemoryLayout<atg_rule_desc_t>.size),
            value_type: typeID(for: Value.self),
            compare_mode: policy.cMode,
            eval: { cCtx, context in
                guard let cCtx, let context else { return }
                RuleRecord.with(context) { record, graph in
                    ActiveEvalContext.with(graph: graph, cCtx: cCtx) { record.run(cCtx, in: graph) }
                }
            },
            rule_ctx: Unmanaged.passRetained(record).toOpaque(),
            destroy_ctx: { RuleRecord.release($0) },
            initial_value: nil,
            initial_in_cycle: { context, out in
                guard let context, let out else { return false }
                return RuleRecord.with(context) { record, _ in record.giveInitialValue(to: out) } ?? false
            },
            threads: record.flags.threads,
            body_size: UInt32(clamping: record.layout.size),
            body_alignment: UInt32(record.layout.alignment)
        )
        var id: atg_attr_id_t = 0
        atgCheck(atg_attr_create_rule(handle, subgraph.id, &desc, &id))
        return Attribute(link: subgraph.link, id: id)
    }

    /// Creates a rule that can yield while waiting for dependencies.
    /// - Parameter rule: The resumable rule value retained by the graph until its node dies.
    /// - Parameter policy: The output comparison policy used for propagation cuts.
    /// - Returns: An attribute representing the resumable rule output.
    public func makeResumableRule<R: ResumableRule>(_ rule: R,
                                                    policy: ValuePolicy = .viewValue) -> Attribute<R.Value> {
        let sg = Subgraph.current ?? rootSubgraph
        var desc = atg_resumable_rule_desc_t(
            struct_size: UInt32(MemoryLayout<atg_resumable_rule_desc_t>.size),
            value_type: typeID(for: R.Value.self),
            compare_mode: policy.cMode,
            resume: { cCtx, context in
                guard let cCtx, let context else { return .finished }
                return RuleRecord.with(context) { record, graph in
                    ActiveEvalContext.with(graph: graph, cCtx: cCtx) { record.resume(cCtx, in: graph) }
                } ?? .finished
            },
            rule_ctx: Unmanaged.passRetained(ResumableRuleRecord(rule, in: sg.graph) as RuleRecord).toOpaque(),
            destroy_ctx: { RuleRecord.release($0) },
            initial_value: nil,
            initial_in_cycle: nil,
            threads: UInt32(ATG_RULE_MAIN_THREAD.rawValue)
        )
        var id: atg_attr_id_t = 0
        atgCheck(atg_attr_create_resumable_rule(handle, sg.id, &desc, &id))
        return Attribute(link: sg.link, id: id)
    }
}

private struct ClosureRule<Value>: Rule {
    let body: () -> Value
    var value: Value { body() }
}

extension Attribute {
    /// Creates a rule attribute in `Subgraph.current`.
    /// - Parameter rule: The rule whose output type matches `Value`. A current subgraph is required.
    public init<R: Rule>(_ rule: R) where R.Value == Value {
        guard let sg = Subgraph.current else {
            preconditionFailure("attempting to create attribute with no subgraph")
        }
        self = sg.graph.makeRule(rule)
    }
}
