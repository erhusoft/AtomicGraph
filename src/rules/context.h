// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  context.h
//  Created by erhusoft on 2026-12-13.

#pragma once
#include "subgraphs/graph.h"
#include <algorithm>
namespace atg {
/// Evaluation context passed to rule coroutines for reading dependencies and inspecting change state.
class Context {
    Graph& graph_;
    Id self_;
    bool gaveChange_ = false;
public:
    /// Creates an evaluation context bound to `graph` and the executing attribute `self`.
    Context(Graph& graph, Id self) : graph_(graph), self_(self) {}

    /// Awaitable suspending the rule to read `attribute`, optionally recording a dependency edge.
    template<class T> struct Read {
        Graph& graph;
        Attribute<T> attribute;
        bool dependency;
        bool syncMainRef = false;
        /// Always suspends so the graph can update the requested dependency.
        bool await_ready() const noexcept { return false; }
        /// Records the requested dependency on the suspended rule.
        void await_suspend(RuleTask::Handle h) const noexcept {
            h.promise().requested = attribute.id;
            h.promise().dependency = dependency;
            h.promise().syncMainRef = syncMainRef;
        }
        /// Returns the updated value after graph evaluation resumes.
        T await_resume() const { return graph.stored(attribute); }
    };
    /// Reads `attribute` inside a rule; set `dependency = false` to suppress edge registration.
    template<class T> Read<T> read(Attribute<T> attribute, bool dependency = true) {
        return {graph_, attribute, dependency, false};
    }
    /// Reads `attribute` using ``ValueOptions`` (``ValueOptions::incrementGraphVersion`` suppresses edge registration).
    template<class T> Read<T> read(Attribute<T> attribute, ValueOptions options) {
        return {graph_, attribute,
                !hasFlag(options, ValueOptions::incrementGraphVersion),
                hasFlag(options, ValueOptions::inputOptionsSyncMainRef)};
    }
    /// Awaitable returning ``ChangedValue<T>`` with both the value and whether it changed since the last run.
    template<class T> struct ReadChanged {
        Context& context;
        Attribute<T> attribute;
        bool dependency;
        bool syncMainRef = false;
        bool await_ready() const noexcept { return false; }
        void await_suspend(RuleTask::Handle h) const noexcept {
            h.promise().requested = attribute.id;
            h.promise().dependency = dependency;
            h.promise().syncMainRef = syncMainRef;
        }
        /// Returns the value together with its change state.
        ChangedValue<T> await_resume() const {
            bool ch = dependency ? context.hasChanged(attribute.id) : false;
            auto flags = ch ? ChangedValueFlags::changed : ChangedValueFlags::none;
            if (syncMainRef && context.graph_.hasMainRef(attribute.id))
                flags = flags | ChangedValueFlags::requiresMainThread;
            return {context.graph_.stored(attribute), ch, flags};
        }
    };
    /// Reads `attribute` and reports whether its value changed since this rule last ran.
    template<class T> ReadChanged<T> readChanged(Attribute<T> attribute, ValueOptions options = ValueOptions::none) {
        return {*this, attribute,
                !hasFlag(options, ValueOptions::incrementGraphVersion),
                hasFlag(options, ValueOptions::inputOptionsSyncMainRef)};
    }
    /// Awaitable reading a ``WeakAttribute<T>``, returning `std::nullopt` without suspending if the target is dead.
    template<class T> struct ReadWeak {
        Graph& graph;
        std::optional<Attribute<T>> resolved;
        bool dependency;
        bool await_ready() const noexcept { return !resolved.has_value(); }
        void await_suspend(RuleTask::Handle h) const noexcept {
            h.promise().requested = resolved->id;
            h.promise().dependency = dependency;
        }
        /// Returns the resolved value when the attribute is present.
        std::optional<T> await_resume() const {
            if (!resolved) return std::nullopt;
            return graph.stored(*resolved);
        }
    };
    /// Reads a ``WeakAttribute<T>`` if alive (recording a dependency), or yields `std::nullopt` if freed.
    template<class T> ReadWeak<T> readWeak(WeakAttribute<T> weak, ValueOptions options = ValueOptions::none) {
        return {graph_, graph_.resolve(weak), !hasFlag(options, ValueOptions::incrementGraphVersion)};
    }
    /// Awaitable reading an ``OptionalAttribute<T>``, returning `std::nullopt` if empty.
    template<class T> struct ReadOptional {
        Graph& graph;
        std::optional<Attribute<T>> attribute;
        bool dependency;
        bool await_ready() const noexcept { return !attribute.has_value(); }
        void await_suspend(RuleTask::Handle h) const noexcept {
            h.promise().requested = attribute->id;
            h.promise().dependency = dependency;
        }
        std::optional<T> await_resume() const {
            if (!attribute) return std::nullopt;
            return graph.stored(*attribute);
        }
    };
    /// Reads an ``OptionalAttribute<T>`` if non-empty, or yields `std::nullopt` without recording a dependency.
    template<class T> ReadOptional<T> readOptional(OptionalAttribute<T> opt, ValueOptions options = ValueOptions::none) {
        return {graph_, opt.attribute, !hasFlag(options, ValueOptions::incrementGraphVersion)};
    }
    /// Returns this attribute's previous value if one has already been materialized.
    template<class T> std::optional<T> previous() const {
        auto& value = graph_.node(self_).value;
        if (!value.has_value()) return {};
        return std::any_cast<T>(value);
    }
    /// Returns `true` if this attribute currently holds a previously materialized value.
    bool hasValue() const { return graph_.node(self_).value.has_value(); }
    /// Returns `true` if input `source` changed since this rule last ran.
    bool hasChanged(Id source) const {
        const auto& n = graph_.node(self_);
        // The one that it reads, or else one that it was given.
        const auto isIt = [&](const InputEdge& e) { return e.source == source; };
        auto i = std::find_if(n.inputs.begin(), n.inputs.end(), [&](const auto& e) { return isIt(e) && !e.always; });
        if (i == n.inputs.end()) i = std::find_if(n.inputs.begin(), n.inputs.end(), isIt);
        return i != n.inputs.end() && (i->changed || (graph_.contains(source) && i->seen != graph_.node(source).version));
    }
    /// Returns `true` if any recorded input (excluding `excluded`) changed since this rule last ran.
    bool anyInputsChanged(const std::vector<Id>& excluded = {}) const {
        graph_.settleInputs(graph_.node(self_));
        for (auto& e : graph_.node(self_).inputs) {
            e.read = true;
            // One that was brought up to date after the run began has another version.
            const bool changed = e.changed || (graph_.contains(e.source) && e.seen != graph_.node(e.source).version);
            if (changed && std::find(excluded.begin(), excluded.end(), e.source) == excluded.end())
                return true;
        }
        return false;
    }
    /// Gives the attribute a value before the rule ends, as many times as there is something to give.
    ///
    /// Each one is compared with the one there is, which stays if they are equal. Otherwise the readers of the attribute
    /// have to run, even if the rule goes back later to the value it had.
    void give(std::any value) { gaveChange_ |= graph_.commitValue(self_, std::move(value)); }
    /// Whether some of what ``give`` got was not equal to what there was.
    bool gaveChange() const { return gaveChange_; }
    /// Returns the ``Id`` of the attribute currently being evaluated.
    Id attribute() const { return self_; }
};
}

#include "rules/combinators.h"
