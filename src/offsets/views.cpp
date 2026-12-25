// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  views.cpp
//  Created by erhusoft on 2026-12-13.

#include "subgraphs/graph.h"
#include <algorithm>
#include <unordered_set>
namespace atg {
Id Graph::outputTarget(Id source) const {
    while (node(source).kind == NodeKind::offset) source = node(source).source;
    return source;
}
void Graph::registerOutput(Id target, Id reader, Id input) {
    auto& source = node(target);
    if (source.terminalOutputs.size() == source.outputCapacity) {
        source.outputCapacity = source.outputCapacity ? source.outputCapacity * 2 : 2;
        subgraph(source.owner).zone.reallocate(source.outputBlock, source.outputCapacity * 4, 4);
    }
    source.terminalOutputs.push_back({reader, input});
}
void Graph::releaseOutput(const InputEdge& edge, Id reader) {
    if (!contains(edge.outputTarget)) return;
    auto& target = node(edge.outputTarget);
    auto& outputs = target.terminalOutputs;
    auto position = std::find_if(outputs.begin(), outputs.end(),
        [slot = OutputEdge{reader, edge.source}](const auto& other) { return other == slot; });
    if (position == outputs.end()) return;
    // Native slots are keyed by reader. Keep the input associated with the surviving slot
    // when two edges from the same reader into this producer use different projections.
    auto first = std::find_if(outputs.begin(), position, [&](const auto& slot) { return slot.reader == reader; });
    position->input = first->input;
    *first = outputs.back();
    outputs.pop_back();
}
void Graph::rebuildView(Id id) {
    const auto& n = node(id);
    if (!contains(n.source)) return;
    recordRead(id, n.source, true, true, n.kind == NodeKind::indirect);
}
const std::any& Graph::valueOf(Id id) const {
    static const std::any none;
    // Those that take a part, from the last one to the first. Most often there is one.
    const Projection* first = nullptr;
    std::vector<const Projection*> others;
    for (; node(id).kind != NodeKind::direct; id = node(id).source) {
        const auto& n = node(id);
        if (!contains(n.source)) return none;
        if (!n.projection->taker()) continue;
        if (first) others.push_back(first);
        first = n.projection.get();
    }
    const auto& whole = node(id).value;
    if (!first || !whole.has_value()) return whole;
    const auto* seen = &first->of(whole, first->seen);
    for (auto next = others.rbegin(); next != others.rend(); ++next) seen = &(*next)->of(*seen, (*next)->seen);
    return *seen;
}
std::pair<Id, std::shared_ptr<const Part>> Graph::placeOf(Id given) const {
    if (node(given).kind != NodeKind::offset) return {given, nullptr};
    auto part = std::make_shared<Part>();
    part->given = given; part->equal = node(given).equal;
    std::vector<TakePart> steps;
    auto id = given;
    for (; contains(id) && node(id).kind == NodeKind::offset; id = node(id).source) {
        const auto& projection = *node(id).projection;
        const bool known = part->start != unknownStart && projection.start != unknownStart;
        part->start = known ? part->start + projection.start : unknownStart;
        part->fullRange &= projection.fullRange;
        if (projection.take) steps.push_back(projection.take);
    }
    if (steps.size() == 1) part->take = std::move(steps.front());
    else if (!steps.empty()) part->take = [steps = std::move(steps)](const std::any& whole, std::any& part) {
        steps.back()(whole, part);
        for (auto step = steps.rbegin() + 1; step != steps.rend(); ++step) {
            auto outer = std::move(part);
            (*step)(outer, part);
        }
    };
    return {contains(id) ? id : Id{}, std::move(part)};
}
void Graph::refreshView(Id id) {
    auto& n = node(id);
    if (!contains(n.source)) throw std::logic_error("Attribute follows nothing: its source is gone");
    if (!node(n.source).hasValue()) throw std::logic_error("Indirect source has no value");
    auto& projection = *n.projection;
    if (n.force) ++n.version;
    projection.isKnown = true; projection.hasChanged = false;
    for (auto& e : n.inputs) { e.seen = node(e.source).version; e.changed = false; }
}
void Graph::settleView(Id id) {
    std::vector<Id> views;
    for (; node(id).kind != NodeKind::direct && (node(id).dirty || node(id).pendingView); id = node(id).source)
        views.push_back(id);
    for (; !views.empty(); views.pop_back()) {
        auto& n = node(views.back());
        const auto dependency = n.dependency();
        refreshView(views.back());
        // Its dependency may still give it another source.
        n.dirty = node(n.source).dirty || (contains(dependency) && node(dependency).dirty);
        n.force = false; n.pendingView = false;
    }
}
void Graph::refreshViews(Id id) {
    std::vector<Id> sources{id};
    while (!sources.empty()) {
        const auto source = sources.back();
        sources.pop_back();
        for (auto view : node(source).outputs) {
            const auto& n = node(view);
            // One that is out of date is refreshed when it is read.
            if (n.kind == NodeKind::direct || n.dirty || n.source != source) continue;
            refreshView(view);
            sources.push_back(view);
        }
    }
}
bool Graph::follows(Id id, Id other) const {
    std::vector<Id> stack{id}; std::unordered_set<std::uint64_t> seen;
    while (!stack.empty()) {
        const auto next = stack.back(); stack.pop_back();
        if (next == other) return true;
        // A rule in between makes it a cycle like any other, which its evaluation can end.
        if (!contains(next) || node(next).kind == NodeKind::direct || !seen.insert(next.raw()).second) continue;
        for (const auto& e : node(next).inputs) stack.push_back(e.source);
    }
    return false;
}
void Graph::moveView(Id id, Id source, std::shared_ptr<const Part> part) {
    auto& n = node(id);
    auto& projection = *n.projection;
    if (const auto before = n.source; before != source) {
        n.source = source;
        if (before != projection.dependency) removeInput(id, before);
        if (source && source != projection.dependency) recordRead(id, source, true, true, true);
    }
    projection.fullRange = !part || part->fullRange;
    projection.part = std::move(part);
    n.dirty = true;
    if (!source) return;
    n.equal = projection.part ? projection.part->equal : node(source).equal;
    for (auto& e : n.inputs) if (e.source == source) e.seen = node(source).version;
}
void Graph::redirect(Id id, Id source, std::shared_ptr<const Part> part) {
    moveView(id, source, std::move(part));
    auto& n = node(id);
    ++n.version;
    // Native redirects mark downstream range edges without comparing projected values.
    std::vector<Id> views{n.outputs.begin(), n.outputs.end()};
    std::unordered_set<std::uint64_t> visited;
    while (!views.empty()) {
        auto view = views.back(); views.pop_back();
        if (!contains(view) || !visited.insert(view.raw()).second) continue;
        auto& dependent = node(view);
        if (dependent.kind == NodeKind::direct) continue;
        ++dependent.version;
        views.insert(views.end(), dependent.outputs.begin(), dependent.outputs.end());
    }
    propagate(id);
}
void Graph::fallBack(Id id, bool quiet) {
    auto& n = node(id);
    const auto& projection = *n.projection;
    const auto first = projection.initialSource;
    // With no one to tell of a loop, it is left without a source.
    const bool remains = first != n.source && contains(first) && isValid(node(first).owner) && !follows(first, id);
    const auto source = remains ? first : Id{};
    if (!quiet && !traces_.empty()) emitTrace(TraceEventKind::setSource, id, source);
    if (!quiet && traceTable_ && traceTable_->indirectNodeSetSource) traceTable_->indirectNodeSetSource(id, source);
    moveView(id, source, remains ? projection.initialPart : nullptr);
    // What is seen through it is read again too, and is no news either.
    std::vector<Id> views{id};
    while (!views.empty()) {
        const auto view = views.back(); views.pop_back();
        for (auto out : node(view).outputs) {
            auto& dependent = node(out);
            if (dependent.kind == NodeKind::direct || dependent.source != view) continue;
            dependent.dirty = true;
            views.push_back(out);
        }
    }
}
void Graph::setSource(Id id, Id source) {
    if (!source) return resetSource(id);
    auto& n = node(id); auto& s = node(source);
    if (n.kind != NodeKind::indirect) throw std::invalid_argument("Source requires mutable indirect");
    if (n.type != s.type) throw std::invalid_argument("Source type mismatch");
    if (follows(source, id)) throw std::logic_error("Indirect cycle");
    if (!traces_.empty()) emitTrace(TraceEventKind::setSource, id, source);
    if (traceTable_ && traceTable_->indirectNodeSetSource) traceTable_->indirectNodeSetSource(id, source);
    auto [attribute, part] = placeOf(source);
    auto& current = n.projection->part;
    if (n.source == attribute && (part && current ? part->isSame(*current) : part == current)) {
        current = std::move(part);
        return;
    }
    ++changeCount_;
    redirect(id, attribute, std::move(part));
}
void Graph::resetSource(Id id) {
    auto& n = node(id);
    if (n.kind != NodeKind::indirect) throw std::invalid_argument("Source requires mutable indirect");
    const auto first = contains(n.projection->initialSource) ? n.projection->initialSource : Id{};
    if (first && follows(first, id)) throw std::logic_error("Indirect cycle");
    if (!traces_.empty()) emitTrace(TraceEventKind::setSource, id, first);
    if (traceTable_ && traceTable_->indirectNodeSetSource) traceTable_->indirectNodeSetSource(id, first);
    ++changeCount_;
    redirect(id, first, first ? n.projection->initialPart : nullptr);
}
void Graph::setDependency(Id id, Id dependency) {
    auto& n = node(id);
    if (n.kind != NodeKind::indirect) throw std::invalid_argument("Dependency requires mutable indirect");
    if (dependency) node(dependency);
    if (dependency == id) throw std::logic_error("Indirect dependency cycle");
    if (!traces_.empty()) emitTrace(TraceEventKind::setDependency, id, dependency);
    if (traceTable_ && traceTable_->indirectNodeSetDependency) traceTable_->indirectNodeSetDependency(id, dependency);
    const auto before = std::exchange(n.projection->dependency, dependency);
    if (before == dependency) return;
    if (before && before != n.source) removeInput(id, before);
    if (!dependency) return;
    if (dependency != n.source) recordRead(id, dependency, true, true, true);
    if (node(dependency).dirty || node(dependency).pendingView) { n.dirty = true; propagate(id); }
}
}
