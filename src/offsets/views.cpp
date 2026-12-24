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
    auto position = std::find(outputs.begin(), outputs.end(), OutputEdge{reader, edge.source});
    if (position == outputs.end()) return;
    // Native slots are keyed by reader. Keep the input associated with the surviving slot
    // when two edges from the same reader into this producer use different projections.
    auto first = std::find_if(outputs.begin(), position, [&](const auto& slot) { return slot.reader == reader; });
    position->input = first->input;
    *first = outputs.back();
    outputs.pop_back();
}
void Graph::rebuildView(Id id) {
    auto& n = node(id);
    const auto dependency = n.dependency();
    removeAllInputs(id);
    if (contains(n.source)) recordRead(id, n.source, true, true, n.kind == NodeKind::indirect);
    if (contains(dependency) && dependency != n.source)
        recordRead(id, dependency, true, true, n.kind == NodeKind::indirect);
    if (contains(n.source)) {
        auto& value = node(n.source).seen();
        if (value.has_value()) n.projection->observed = n.projection->project(value);
    }
}
void Graph::refreshView(Id id) {
    auto& n = node(id);
    auto& source = node(n.source);
    if (!source.value.has_value()) throw std::logic_error("Indirect source has no value");
    auto& projection = *n.projection;
    auto value = projection.project(source.value);
    bool sourceChanged = false;
    for (auto& e : n.inputs) if (e.source == n.source) sourceChanged = e.seen != source.version;
    bool changed = !n.value.has_value() || !n.equal(n.value, value) || n.force || projection.sticky
        || ((n.kind == NodeKind::indirect || projection.fullRange) && sourceChanged);
    n.value = std::move(value); projection.observed = n.value; projection.sticky = false;
    if (changed) ++n.version;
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
void Graph::setSource(Id id, Id source) {
    auto& n = node(id); auto& s = node(source);
    if (n.kind != NodeKind::indirect) throw std::invalid_argument("Source requires mutable indirect");
    if (n.type != s.type) throw std::invalid_argument("Source type mismatch");
    std::vector<Id> stack{source}; std::unordered_set<std::uint64_t> seen;
    while (!stack.empty()) {
        auto next = stack.back(); stack.pop_back();
        if (next == id) throw std::logic_error("Indirect cycle");
        if (!seen.insert(next.raw()).second) continue;
        // A rule in between makes it a cycle like any other, which its evaluation can end.
        if (node(next).kind == NodeKind::direct) continue;
        for (auto& e : node(next).inputs) stack.push_back(e.source);
    }
    if (!traces_.empty()) emitTrace(TraceEventKind::setSource, id, source);
    if (traceTable_ && traceTable_->indirectNodeSetSource) traceTable_->indirectNodeSetSource(id, source);
    if (n.source == source) return;
    n.source = source; n.dirty = true; n.force = true;
    rebuildView(id);
    // Native redirects mark downstream range edges without comparing projected values.
    std::vector<Id> views{n.outputs.begin(), n.outputs.end()};
    std::unordered_set<std::uint64_t> visited;
    while (!views.empty()) {
        auto view = views.back(); views.pop_back();
        if (!contains(view) || !visited.insert(view.raw()).second) continue;
        auto& dependent = node(view);
        if (dependent.kind == NodeKind::direct) continue;
        dependent.projection->sticky = true;
        views.insert(views.end(), dependent.outputs.begin(), dependent.outputs.end());
    }
    propagate(id);
}
void Graph::setDependency(Id id, Id dependency) {
    auto& n = node(id);
    if (n.kind != NodeKind::indirect) throw std::invalid_argument("Dependency requires mutable indirect");
    if (dependency) node(dependency);
    if (dependency == id) throw std::logic_error("Indirect dependency cycle");
    if (n.dependency() == dependency) return;
    n.projection->dependency = dependency; n.dirty = true; n.force = true;
    if (!traces_.empty()) emitTrace(TraceEventKind::setDependency, id, dependency);
    if (traceTable_ && traceTable_->indirectNodeSetDependency) traceTable_->indirectNodeSetDependency(id, dependency);
    rebuildView(id); propagate(id);
}
}
