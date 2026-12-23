// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  RuleContext.swift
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

    /// Reads a dependency and reports whether it changed since this rule last ran.
    /// - Parameter dep: The dependency attribute to read.
    /// - Returns: The dependency value and the change indicator, which is `true` outside evaluation.
    public func changedValue<T>(of dep: Attribute<T>) -> (value: T, changed: Bool) {
        if let cCtx {
            return readChanged(dep, in: graph, context: cCtx)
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
        get {
            if let active = ActiveEvalContext.current, let cCtx = cCtx ?? (attribute.id == active.selfId ? active.cCtx : nil) {
                active.reads &+= 1
                let tid = graph.typeID(for: Value.self)
                let known: Value? = withUnsafeTemporaryAllocation(of: Value.self, capacity: 1) { buffer in
                    let value = buffer.baseAddress!
                    var hasValue = false
                    if active.hasPendingOutput {
                        atgCheck(atg_eval_get_output(cCtx, tid, value, &hasValue))
                    }
                    if !hasValue, attribute.id == active.selfId {
                        atgCheck(atg_eval_get_previous(cCtx, tid, value, &hasValue))
                    }
                    return hasValue ? value.move() : nil
                }
                if let known { return known }
            }
            return attribute.value
        }
        nonmutating set {
            let active = ActiveEvalContext.current
            if let cCtx = cCtx ?? (attribute.id == active?.selfId ? active?.cCtx : nil) {
                active?.hasPendingOutput = true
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

    /// Reads a dependency and reports whether it changed since this attribute last ran.
    /// - Parameter dep: The dependency attribute to read.
    /// - Returns: The dependency value and the change indicator, which is `true` when this attribute is not the one
    ///   being evaluated.
    public func changedValue<T>(of dep: Attribute<T>) -> (value: T, changed: Bool) {
        if let active = ActiveEvalContext.current, active.selfId == attribute.rawValue {
            active.reads &+= 1
            return readChanged(dep, in: active.graph, context: active.cCtx)
        }
        return (dep.value, true)
    }
}

extension RuleContext {
    /// Checks whether any input attribute (excluding `excluding`) changed. Only valid during evaluation.
    /// - Parameter excluding: Attributes to exclude from the check.
    /// - Returns: `true` if any non-excluded input changed.
    public func anyInputsChanged(excluding: [AnyAttribute] = []) -> Bool {
        guard let context = cCtx ?? ActiveEvalContext.current?.cCtx else {
            preconditionFailure("anyInputsChanged(excluding:) requires an attribute being evaluated")
        }
        let excluded = excluding.map(\.rawValue)
        var changed = false
        excluded.withUnsafeBufferPointer { buffer in
            atgCheck(atg_eval_any_inputs_changed(context, buffer.baseAddress, buffer.count, &changed))
        }
        return changed
    }
}

func readChanged<T>(_ dep: Attribute<T>, in graph: Graph, context: OpaquePointer) -> (value: T, changed: Bool) {
    let tid = graph.typeID(for: T.self)
    let buf = UnsafeMutablePointer<T>.allocate(capacity: 1)
    defer { buf.deallocate() }
    var changed = false
    atgCheck(atg_eval_read_changed(context, dep.id, tid, buf, &changed))
    return (buf.move(), changed)
}
