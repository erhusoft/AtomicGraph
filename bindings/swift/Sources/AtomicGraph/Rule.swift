// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  Rule.swift
//  Created by erhusoft on 2026-12-13.

import CAtomicGraph
import Foundation

/// The address of the running evaluation of each thread. Every read of an attribute looks at it.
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

final class ActiveEvalContext {
    /// The graph being evaluated. Not retained: Foundation may autorelease this context after the thread-local
    /// lookup, and the graph is always alive while one of its rules runs.
    unowned let graph: Graph
    private(set) var cCtx: OpaquePointer
    private(set) var selfId: atg_attr_id_t = 0
    /// Whether the rule has given its output to the C context.
    var hasPendingOutput = false

    init(graph: Graph, cCtx: OpaquePointer) {
        self.graph = graph
        self.cCtx = cCtx
        begin(cCtx)
    }

    private func begin(_ cCtx: OpaquePointer) {
        self.cCtx = cCtx
        hasPendingOutput = false
        atgCheck(atg_eval_self(cCtx, &selfId))
    }

    static var current: ActiveEvalContext? {
        ThreadSlot.object.map { Unmanaged<ActiveEvalContext>.fromOpaque($0).takeUnretainedValue() }
    }

    static func clearCurrent() {
        ThreadSlot.object = nil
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

    /// Reads a part of the value of an attribute without copying the rest of it.
    func borrow<T, Part>(_ attr: Attribute<T>, _ body: (UnsafePointer<T>) -> Part) -> Part {
        if isForeign(attr.id) { return withUnsafePointer(to: readForeign(attr), body) }
        var value: UnsafeRawPointer?
        atgCheck(atg_eval_borrow(cCtx, attr.id, graph.typeID(for: T.self), &value))
        return body(value!.assumingMemoryBound(to: T.self))
    }

    func read<T>(_ attr: Attribute<T>) -> T {
        if isForeign(attr.id) { return readForeign(attr) }
        let tid = graph.typeID(for: T.self)
        return withUnsafeTemporaryAllocation(of: T.self, capacity: 1) { buffer in
            let value = buffer.baseAddress!
            atgCheck(atg_eval_read(cCtx, attr.id, tid, value))
            return value.move()
        }
    }
}

/// Synchronous pure rule whose `value` is recomputed when its dependencies change.
public protocol Rule {
    /// The value type produced by this rule.
    associatedtype Value
    /// Computes the rule output; attribute reads inside it register dependencies.
    var value: Value { get }
}

/// Synchronous stateful rule that updates its own output via `RuleContext`.
public protocol StatefulRule {
    /// The value type produced by this rule.
    associatedtype Value
    /// Updates the stateful rule output during graph evaluation.
    mutating func updateValue()
}

extension Attribute {
    /// Creates a stateful rule attribute in `Subgraph.current`.
    /// - Parameter rule: The stateful rule whose output type matches `Value`.
    public init<R: StatefulRule>(_ rule: R) where R.Value == Value {
        self.init(StatefulRuleWrapper(rule: rule))
    }
}

protocol MutableRuleBoxProtocol: AnyObject {
    func mutate<Body>(as bodyType: Body.Type, _ body: (inout Body) -> Void)
}

private final class MutableRuleBox<R: Rule>: MutableRuleBoxProtocol {
    var rule: R
    init(_ rule: R) { self.rule = rule }
    func mutate<Body>(as bodyType: Body.Type, _ body: (inout Body) -> Void) {
        if let wrapper = rule as? StatefulRuleUnwrapping {
            wrapper.mutateWrapped(as: bodyType, body)
            return
        }
        if var typed = rule as? Body {
            body(&typed)
            if let updated = typed as? R {
                rule = updated
            }
        }
    }
}

/// Gives body mutation access to the stateful rule held by its `Rule` adapter.
private protocol StatefulRuleUnwrapping: AnyObject {
    /// Runs the rule, which gives its output to the C context by itself.
    func update()
    func mutateWrapped<Body>(as bodyType: Body.Type, _ body: (inout Body) -> Void)
}

private final class StatefulRuleWrapper<R: StatefulRule>: Rule, StatefulRuleUnwrapping {
    var rule: R
    func mutateWrapped<Body>(as bodyType: Body.Type, _ body: (inout Body) -> Void) {
        if var typed = rule as? Body {
            body(&typed)
            if let updated = typed as? R {
                rule = updated
            }
        }
    }
    init(rule: R) {
        self.rule = rule
    }
    func update() { rule.updateValue() }
    /// What there was before, for a rule that gave nothing.
    var value: R.Value { rule.value }
}

extension StatefulRule {
    /// The active rule evaluation context during `updateValue()`.
    public var context: RuleContext<Value> {
        guard let active = ActiveEvalContext.current else {
            fatalError("StatefulRule.context accessed outside active evaluation")
        }
        return RuleContext<Value>(
            graph: active.graph,
            attribute: Attribute<Value>(graph: active.graph, id: active.selfId),
            cCtx: active.cCtx
        )
    }

    /// Whether the stateful rule currently has a stored output value.
    public var hasValue: Bool {
        guard let active = ActiveEvalContext.current else { return false }
        if active.hasPendingOutput { return true }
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

private final class RuleBox<R: Rule> {
    let graph: Graph
    let rule: R
    let tid: atg_type_id_t
    init(graph: Graph, rule: R, tid: atg_type_id_t) {
        self.graph = graph
        self.rule = rule
        self.tid = tid
    }
}

private final class StatefulRuleBox<R: StatefulRule> {
    let graph: Graph
    var rule: R
    let tid: atg_type_id_t
    init(graph: Graph, rule: R, tid: atg_type_id_t) {
        self.graph = graph
        self.rule = rule
        self.tid = tid
    }
}

private final class ResumableRuleBox<R: ResumableRule> {
    let graph: Graph
    var rule: R
    let tid: atg_type_id_t
    init(graph: Graph, rule: R, tid: atg_type_id_t) {
        self.graph = graph
        self.rule = rule
        self.tid = tid
    }
}

private final class AnyRuleThunk {
    let run: (OpaquePointer) -> Void
    private let box: AnyObject
    private weak var graph: Graph?
    private var id: atg_attr_id_t?

    init(box: AnyObject, _ run: @escaping (OpaquePointer) -> Void) {
        self.box = box
        self.run = run
    }

    /// Makes the rule reachable as that of attribute `id`, for as long as the node lives.
    func register(_ id: atg_attr_id_t, in graph: Graph) {
        self.id = id
        self.graph = graph
        graph.ruleBoxes[id] = WeakRuleBox(box: box)
    }

    /// The graph releases it when the node dies. The rule goes with it: the graph only knew of it.
    deinit {
        guard let id, let graph, graph.ruleBoxes[id]?.box === box else { return }
        graph.ruleBoxes[id] = nil
    }
}

/// The rule of a living attribute, which its node keeps alive.
struct WeakRuleBox {
    weak var box: AnyObject?
}

private final class AnyResumableThunk {
    let resume: (OpaquePointer) -> atg_rule_step_t
    init(_ resume: @escaping (OpaquePointer) -> atg_rule_step_t) { self.resume = resume }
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
        let sg = Subgraph.current ?? rootSubgraph
        let tid = typeID(for: R.Value.self)
        let ruleBox = MutableRuleBox(rule)
        let stateful = rule as? StatefulRuleUnwrapping
        let thunk = AnyRuleThunk(box: ruleBox) { [weak self] cCtx in
            guard let self else { return }
            ActiveEvalContext.with(graph: self, cCtx: cCtx) {
                if let stateful {
                    stateful.update()
                    if ActiveEvalContext.current?.hasPendingOutput == true { return }
                }
                withUnsafeTemporaryAllocation(of: R.Value.self, capacity: 1) { buffer in
                    let out = buffer.baseAddress!
                    out.initialize(to: ruleBox.rule.value)
                    atgCheck(atg_eval_move_output(cCtx, out))
                }
            }
        }
        let box = Unmanaged.passRetained(thunk).toOpaque()
        var desc = atg_rule_desc_t(
            struct_size: UInt32(MemoryLayout<atg_rule_desc_t>.size),
            value_type: tid,
            compare_mode: policy.cMode,
            eval: { cCtx, rawBox in
                guard let cCtx, let rawBox else { return }
                Unmanaged<AnyRuleThunk>.fromOpaque(rawBox).takeUnretainedValue().run(cCtx)
            },
            rule_ctx: box,
            destroy_ctx: { rawBox in
                guard let rawBox else { return }
                Unmanaged<AnyRuleThunk>.fromOpaque(rawBox).release()
            },
            initial_value: nil
        )
        var outId: atg_attr_id_t = 0
        atgCheck(atg_attr_create_rule(handle, sg.id, &desc, &outId))
        thunk.register(outId, in: self)
        return Attribute(graph: self, id: outId)
    }

    /// Creates a rule that can yield while waiting for dependencies.
    /// - Parameter rule: The resumable rule value retained by the graph until its node dies.
    /// - Parameter policy: The output comparison policy used for propagation cuts.
    /// - Returns: An attribute representing the resumable rule output.
    public func makeResumableRule<R: ResumableRule>(_ rule: R,
                                                    policy: ValuePolicy = .viewValue) -> Attribute<R.Value> {
        let sg = Subgraph.current ?? rootSubgraph
        let tid = typeID(for: R.Value.self)
        var mutableRule = rule
        let thunk = AnyResumableThunk { [weak self] cCtx in
            guard let self else { return atg_rule_step_t(kind: ATG_RULE_STEP_FINISHED, input: 0) }
            var rctx = ResumableRuleContext<R.Value>(graph: self, cCtx: cCtx, tid: tid)
            let step = ActiveEvalContext.with(graph: self, cCtx: cCtx) {
                mutableRule.resume(&rctx)
            }
            switch step {
            case .finished:
                return atg_rule_step_t(kind: ATG_RULE_STEP_FINISHED, input: 0)
            case .needsInput(let attr):
                return atg_rule_step_t(kind: ATG_RULE_STEP_NEEDS_INPUT, input: attr.rawValue)
            }
        }
        let box = Unmanaged.passRetained(thunk).toOpaque()
        var desc = atg_resumable_rule_desc_t(
            struct_size: UInt32(MemoryLayout<atg_resumable_rule_desc_t>.size),
            value_type: tid,
            compare_mode: policy.cMode,
            resume: { cCtx, rawBox in
                guard let cCtx, let rawBox else {
                    return atg_rule_step_t(kind: ATG_RULE_STEP_FINISHED, input: 0)
                }
                return Unmanaged<AnyResumableThunk>.fromOpaque(rawBox).takeUnretainedValue().resume(cCtx)
            },
            rule_ctx: box,
            destroy_ctx: { rawBox in
                guard let rawBox else { return }
                Unmanaged<AnyResumableThunk>.fromOpaque(rawBox).release()
            },
            initial_value: nil
        )
        var outId: atg_attr_id_t = 0
        atgCheck(atg_attr_create_resumable_rule(handle, sg.id, &desc, &outId))
        return Attribute(graph: self, id: outId)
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
