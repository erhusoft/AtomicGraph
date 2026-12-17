// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  collection.cpp
//  Created by erhusoft on 2026-12-13.

#include "subgraphs/graph.h"
#include <algorithm>
namespace atg {
void Graph::parkIfUnreferenced(Id id) {
    if (contains(id) && node(id).outputs.empty()) subgraph(node(id).owner).cache.park(id);
}
void Graph::removeAllInputs(Id id) {
    auto& n = node(id);
    for (auto& edge : n.inputs) if (contains(edge.source)) {
        releaseOutput(edge, id);
        std::erase(node(edge.source).outputs, id); parkIfUnreferenced(edge.source);
    }
    n.inputs.clear();
}
void Graph::freeNode(Id id) {
    if (!contains(id)) return;
    disconnectNode(id);
    destroyNode(id);
}
void Graph::disconnectNode(Id id) {
    if (!contains(id)) return;
    auto& n = node(id);
    if (!subgraph(n.owner).removing) {
        removeAllInputs(id);
    } else {
        for (const auto& edge : n.inputs) {
            if (!contains(edge.source) || subgraph(node(edge.source).owner).removing) continue;
            releaseOutput(edge, id);
            std::erase(node(edge.source).outputs, id);
            parkIfUnreferenced(edge.source);
        }
    }
    auto outputs = n.outputs;
    for (auto consumer : outputs) if (contains(consumer)) {
        auto& other = node(consumer);
        if (subgraph(other.owner).removing) continue;
        if (n.kind == NodeKind::offset && other.kind == NodeKind::indirect) {
            // Native offset removal stops at an intermediate offset in the
            // removal batch. A removed terminal producer still cleans up its
            // own outputs, including producers already queued for teardown.
            auto source = n.source;
            bool blocked = false;
            while (contains(source) && node(source).kind == NodeKind::offset) {
                blocked |= subgraph(node(source).owner).removing;
                source = node(source).source;
            }
            if (blocked && contains(source) && !subgraph(node(source).owner).falling) continue;
        }
        bool hadInput = false;
        for (auto& e : other.inputs) if (e.source == id) { releaseOutput(e, consumer); hadInput = true; }
        std::erase_if(other.inputs, [&](auto& e) { return e.source == id; });
        if (hadInput && !traces_.empty() && other.kind == NodeKind::direct && other.owner != n.owner) {
            emitTrace(TraceEventKind::removeEdge, consumer, id);
        }
        if (other.owner != n.owner && other.kind != NodeKind::direct) {
            if (other.kind == NodeKind::offset) detachOffsetReaders(consumer);
            bool isMutableIndirect = other.kind == NodeKind::indirect;
            if (other.dependency == id) {
                other.dependency = {};
                if (isMutableIndirect && !traces_.empty()) {
                    emitTrace(TraceEventKind::setDependency, consumer, Id{});
                }
            }
            if (other.source == id) {
                other.source = other.initialSource != id && contains(other.initialSource)
                    && isValid(node(other.initialSource).owner) ? other.initialSource : Id{};
                if (isMutableIndirect && !traces_.empty()) {
                    emitTrace(TraceEventKind::setSource, consumer, other.source);
                }
            }
            rebuildView(consumer); other.dirty = true;
        }
    }
}
void Graph::destroyNode(Id id) {
    if (!contains(id)) return;
    auto& n = node(id);
    auto& sg = subgraph(n.owner);
    bool wasIndirect = n.kind != NodeKind::direct;
    sg.cache.remove(id); std::erase(sg.members, id);
    nodes_.free(id.index()); --nodeCount_;
    if (wasIndirect && liveIndirectNodes_) --liveIndirectNodes_;
}
void Graph::collectCache(std::uint8_t maxAge) {
    if (updating_ || invalidating_ || deferring_) return;
    for (auto& slot : subgraphs_) if (slot.object)
        for (auto id : slot.object->cache.collect(maxAge)) freeNode(id);
}
}
