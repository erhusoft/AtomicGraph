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
void Graph::registerOutput(Id target, Id reader) {
    auto& source = node(target);
    if (source.propagationOutputs.size() == source.outputCapacity) {
        source.outputCapacity = source.outputCapacity ? source.outputCapacity * 2 : 2;
        subgraph(source.owner).zone.reallocate(source.outputBlock, source.outputCapacity * 4, 4);
    }
    source.propagationOutputs.push_back(reader);
}
void Graph::releaseOutput(const InputEdge& edge, Id reader) {
    if (!contains(edge.outputTarget)) return;
    auto& target = node(edge.outputTarget);
    auto& outputs = target.propagationOutputs;
    auto position = std::find(outputs.begin(), outputs.end(), reader);
    if (position == outputs.end()) return;
    *position = outputs.back();
    outputs.pop_back();
}
void Graph::rebuildView(Id id) {
    auto& n = node(id);
    removeAllInputs(id);
    if (contains(n.source)) recordRead(id, n.source, true, true, n.kind == NodeKind::indirect);
    if (contains(n.dependency) && n.dependency != n.source)
        recordRead(id, n.dependency, true, true, n.kind == NodeKind::indirect);
    if (contains(n.source)) {
        auto& source = node(n.source);
        auto& value = source.kind == NodeKind::direct ? source.value : source.observed;
        if (value.has_value()) n.observed = n.project(value);
    }
}
void Graph::refreshView(Id id) {
    auto& n = node(id);
    auto& source = node(n.source);
    if (!source.value.has_value()) throw std::logic_error("Indirect source has no value");
    auto value = n.project(source.value);
    bool sourceChanged = false;
    for (auto& e : n.inputs) if (e.source == n.source) sourceChanged = e.seen != source.version;
    bool changed = !n.value.has_value() || !n.equal(n.value, value) || n.force || n.sticky
        || ((n.kind == NodeKind::indirect || n.fullRange) && sourceChanged);
    n.value = std::move(value); n.observed = n.value; n.sticky = false;
    if (changed) ++n.version;
    for (auto& e : n.inputs) { e.seen = node(e.source).version; e.changed = false; }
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
        for (auto& e : node(next).inputs) stack.push_back(e.source);
    }
    if (!traces_.empty()) emitTrace(TraceEventKind::setSource, id, source);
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
        dependent.sticky = true;
        views.insert(views.end(), dependent.outputs.begin(), dependent.outputs.end());
    }
    propagate(id);
}
void Graph::setDependency(Id id, Id dependency) {
    auto& n = node(id);
    if (n.kind != NodeKind::indirect) throw std::invalid_argument("Dependency requires mutable indirect");
    if (dependency) node(dependency);
    if (dependency == id) throw std::logic_error("Indirect dependency cycle");
    if (n.dependency == dependency) return;
    n.dependency = dependency; n.dirty = true; n.force = true;
    if (!traces_.empty()) emitTrace(TraceEventKind::setDependency, id, dependency);
    rebuildView(id); propagate(id);
}
}
