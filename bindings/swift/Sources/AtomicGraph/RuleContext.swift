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

    init(graph: Graph, attribute: Attribute<Value>) {
        self.graph = graph
        self.attribute = attribute
    }

    /// The evaluation of the attribute, if its rule is the one that runs. A context may be kept for longer than that.
    private var evaluation: ActiveEvalContext? {
        ActiveEvalContext.current.flatMap { $0.selfId == attribute.id ? $0 : nil }
    }

    /// Reads a dependency and reports whether it changed since this rule last ran. The attribute depends on it even if
    /// its rule has ended, as in ``Graph/inputValue(of:for:)``.
    /// - Parameter dep: The dependency attribute to read.
    /// - Returns: The dependency value and the change indicator.
    public func changedValue<T>(of dep: Attribute<T>) -> (value: T, changed: Bool) {
        graph.changedInputValue(of: dep, for: attribute.identifier)
    }

    /// Reads a dependency through the rule context.
    /// - Parameter dep: The dependency attribute to read.
    /// - Returns: The dependency value.
    public subscript<T>(_ dep: Attribute<T>) -> T {
        changedValue(of: dep).value
    }

    /// Gets or sets the rule output while the rule runs, or else the value of the attribute.
    ///
    /// What is set is the value of the attribute from then on. If it is equal to the one there is, that one stays;
    /// otherwise who reads the attribute has to run, also if the rule goes back later to the value it had.
    public var value: Value {
        get {
            if let active = evaluation {
                active.reads &+= 1
                let tid = graph.typeID(for: Value.self)
                let known: Value? = withUnsafeTemporaryAllocation(of: Value.self, capacity: 1) { buffer in
                    let value = buffer.baseAddress!
                    var hasValue = false
                    atgCheck(atg_eval_get_previous(active.cCtx, tid, value, &hasValue))
                    return hasValue ? value.move() : nil
                }
                if let known { return known }
            }
            return attribute.value
        }
        nonmutating set {
            if let active = evaluation {
                active.hasGivenOutput = true
                withUnsafePointer(to: newValue) { ptr in
                    atgCheck(atg_eval_set_output(active.cCtx, ptr))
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

    /// Reads a dependency and reports whether it changed since this attribute last ran. The attribute depends on it even
    /// if it is not the one being evaluated, as in ``Graph/inputValue(of:for:)``.
    /// - Parameter dep: The dependency attribute to read.
    /// - Returns: The dependency value and the change indicator.
    public func changedValue<T>(of dep: Attribute<T>) -> (value: T, changed: Bool) {
        graph.changedInputValue(of: dep, for: attribute)
    }

    /// Runs a closure in the place of the rule of the attribute.
    ///
    /// What it reads is an input of the attribute, and not of the rule that is running, if any. If the rule of the attribute
    /// does not read it too, it is so until the rule has run once more. There is no output to give there.
    /// - Parameter body: The work to execute.
    public func update(body: () -> Void) {
        withoutActuallyEscaping(body) { body in
            let work = WorkInPlace(graph: graph, body: body)
            withExtendedLifetime(work) {
                atgCheck(atg_attr_with_evaluation(
                    graph.handle, attribute.rawValue,
                    { context, work in
                        let work = Unmanaged<WorkInPlace>.fromOpaque(work!).takeUnretainedValue()
                        ActiveEvalContext.with(graph: work.graph, cCtx: context!, work.body)
                    },
                    Unmanaged.passUnretained(work).toOpaque()))
            }
        }
    }
}

private final class WorkInPlace {
    let graph: Graph
    let body: () -> Void

    init(graph: Graph, body: @escaping () -> Void) {
        self.graph = graph
        self.body = body
    }
}

extension RuleContext {
    /// Runs a closure in the place of the rule of the attribute, as ``AnyRuleContext/update(body:)`` does.
    /// - Parameter body: The work to execute.
    public func update(body: () -> Void) {
        AnyRuleContext(attribute: attribute).update(body: body)
    }

    /// Checks whether any input attribute (excluding `excluding`) changed. Only valid during evaluation.
    /// - Parameter excluding: Attributes to exclude from the check.
    /// - Returns: `true` if any non-excluded input changed.
    public func anyInputsChanged(excluding: [AnyAttribute] = []) -> Bool {
        guard let context = ActiveEvalContext.current?.cCtx else {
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
