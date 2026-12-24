// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  collection.cpp
//  Created by erhusoft on 2026-12-13.

#include "subgraphs/graph.h"
#include <algorithm>
namespace atg {
void Graph::parkIfUnreferenced(Id id) {
    if (contains(id) && node(id).outputs.empty()) subgraph(node(id).owner).park(id);
}
void Graph::removeAllInputs(Id id) {
    auto& n = node(id);
    settleInputs(n);
    for (const auto& edge : n.inputs) {
        releaseOutput(edge, id);
        if (!contains(edge.source)) continue;
        std::erase(node(edge.source).outputs, id); parkIfUnreferenced(edge.source);
    }
    n.inputs.clear(); n.inputRuns.clear();
}
void Graph::freeNode(Id id) {
    if (!contains(id)) return;
    disconnectNode(id);
    destroyNode(id);
}
void Graph::disconnectNode(Id id) {
    if (!contains(id)) return;
    auto& n = node(id);
    const bool removing = subgraph(n.owner).removing;
    settleInputs(n);
    if (!removing) {
        removeAllInputs(id);
    } else {
        for (const auto& edge : n.inputs) {
            if (contains(edge.outputTarget) && !subgraph(node(edge.outputTarget).owner).removing)
                releaseOutput(edge, id);
            if (!contains(edge.source) || subgraph(node(edge.source).owner).removing) continue;
            std::erase(node(edge.source).outputs, id);
            parkIfUnreferenced(edge.source);
        }
    }

    auto disconnect = [&](Id input, Id reader, bool removesSurvivingProjection = false) {
        if (!contains(input) || !contains(reader)) return;
        auto& attribute = node(input);
        auto& other = node(reader);
        if (subgraph(other.owner).removing) return;
        settleInputs(other);
        if (attribute.kind == NodeKind::offset && other.kind == NodeKind::indirect) {
            // Native offset removal stops at an intermediate offset in the
            // removal batch. A removed terminal producer still cleans up its
            // own outputs, including producers already queued for teardown.
            auto source = attribute.source;
            bool blocked = false;
            while (contains(source) && node(source).kind == NodeKind::offset) {
                blocked |= subgraph(node(source).owner).removing;
                source = node(source).source;
            }
            if (blocked && contains(source) && !subgraph(node(source).owner).falling) return;
        }
        bool hadInput = false;
        for (const auto& edge : other.inputs) {
            if (edge.source != input) continue;
            releaseOutput(edge, reader);
            hadInput = true;
        }
        std::erase_if(other.inputs, [&](const auto& edge) { return edge.source == input; });
        const bool reportsRemoval = removesSurvivingProjection || other.owner != attribute.owner;
        if (hadInput && !traces_.empty() && other.kind == NodeKind::direct && reportsRemoval) {
            emitTrace(TraceEventKind::removeEdge, reader, input);
        }
        if (hadInput && traceTable_ && traceTable_->nodeRemoveEdge && other.kind == NodeKind::direct && reportsRemoval) {
            traceTable_->nodeRemoveEdge(reader, input);
        }
        if (other.owner != attribute.owner && other.kind != NodeKind::direct) {
            if (other.kind == NodeKind::offset) detachOffsetReaders(reader);
            bool isMutableIndirect = other.kind == NodeKind::indirect;
            auto& projection = *other.projection;
            if (projection.dependency == input) {
                projection.dependency = {};
                if (isMutableIndirect) {
                    if (!traces_.empty()) emitTrace(TraceEventKind::setDependency, reader, Id{});
                    if (traceTable_ && traceTable_->indirectNodeSetDependency) traceTable_->indirectNodeSetDependency(reader, Id{});
                }
            }
            if (other.source == input) {
                const auto initial = projection.initialSource;
                other.source = initial != input && contains(initial) && isValid(node(initial).owner) ? initial : Id{};
                if (isMutableIndirect) {
                    if (!traces_.empty()) emitTrace(TraceEventKind::setSource, reader, other.source);
                    if (traceTable_ && traceTable_->indirectNodeSetSource) traceTable_->indirectNodeSetSource(reader, other.source);
                }
            }
            rebuildView(reader); other.dirty = true;
        }
        if (hadInput && input != id) std::erase(attribute.outputs, reader);
    };

    // A producer's slot list interleaves its direct readers with readers of its projections.
    // Snapshot it because disconnecting an input can change these slots.
    if (removing) {
        const std::vector<OutputEdge> outputs(n.terminalOutputs.begin(), n.terminalOutputs.end());
        for (const auto& [reader, input] : outputs) {
            if (!contains(reader) || !contains(input)) continue;
            if (node(reader).kind == NodeKind::direct) {
                // The native slot identifies a reader. If several inputs resolve here,
                // each slot removes the first remaining match in the reader's input vector.
                settleInputs(node(reader));
                const auto& inputs = node(reader).inputs;
                auto first = std::find_if(inputs.begin(), inputs.end(), [&](const auto& edge) {
                    return edge.outputTarget == id && contains(edge.source);
                });
                if (first != inputs.end()) {
                    const auto source = first->source;
                    // A projection can survive even though its value producer is removed.
                    disconnect(source, reader, !subgraph(node(source).owner).removing);
                }
            } else if (subgraph(node(input).owner).removing) {
                disconnect(input, reader);
            }
        }
    }
    const auto outputs = n.outputs;
    for (auto reader : outputs) {
        if (!contains(reader)) continue;
        const auto& inputs = node(reader).inputs;
        // The terminal producer handles this edge when it belongs to the same removal batch.
        if (removing && std::any_of(inputs.begin(), inputs.end(), [&](const auto& edge) {
            return edge.source == id && contains(edge.outputTarget) && subgraph(node(edge.outputTarget).owner).removing;
        })) continue;
        disconnect(id, reader);
    }
}
void Graph::destroyNode(Id id) {
    if (!contains(id)) return;
    auto& n = node(id);
    auto& sg = subgraph(n.owner);
    bool wasIndirect = n.kind != NodeKind::direct;
    if (sg.cache) sg.cache->remove(id);
    std::erase(sg.members, id);
    nodes_.free(id.index()); --nodeCount_;
    if (wasIndirect && liveIndirectNodes_) --liveIndirectNodes_;
}
void Graph::collectCache(std::uint8_t maxAge) {
    if (insideUpdate() || invalidating_ || deferring_) return;
    for (auto& slot : subgraphs_) if (slot.object && slot.object->cache)
        for (auto id : slot.object->cache->collect(maxAge)) freeNode(id);
}
}
