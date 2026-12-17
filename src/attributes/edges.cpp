// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  edges.cpp
//  Created by erhusoft on 2026-12-13.

#include "subgraphs/graph.h"
#include <algorithm>
namespace atg {
void Graph::recordRead(Id consumer, Id source, bool read, bool always, bool reserveOutput, bool prefetches) {
    auto& n = node(consumer); auto& s = node(source);
    if (n.kind != NodeKind::direct && !always) throw std::logic_error("Non-direct reader");
    if (consumer == source) throw std::logic_error("Cyclic edge");
    auto srcOffset = s.reservation.offset();
    bool externalAdd = (n.kind == NodeKind::direct && (consumer != evaluating_ || consumer == outsideRunNode_));
    auto position = n.inputs.end();
    if (!n.inputs.empty() && node(n.inputs.back().source).reservation.offset() < srcOffset) {
        position = n.inputs.end();
    } else {
        position = std::lower_bound(n.inputs.begin(), n.inputs.end(), srcOffset,
            [&](auto& e, auto offset) { return node(e.source).reservation.offset() < offset; });
        for (auto it = position; it != n.inputs.end() && node(it->source).reservation.offset() == srcOffset; ++it) {
            if (it->source == source) {
                it->read |= read; it->always |= always; it->prefetches |= prefetches;
                if (externalAdd) it->keepForNextRun = true;
                return;
            }
        }
    }
    if (n.kind == NodeKind::direct && n.inputs.size() == n.inputCapacity) {
        n.inputCapacity = n.inputCapacity ? n.inputCapacity * 2 : 2;
        subgraph(n.owner).zone.reallocate(n.inputBlock, n.inputCapacity * 5, 1);
    }
    const auto target = reserveOutput ? outputTarget(source) : Id{};
    if (target) registerOutput(target, consumer, source);
    InputEdge edge{source, s.version, read, externalAdd ? n.dirty : true, always, externalAdd, prefetches, target};
    n.inputs.insert(position, edge); s.outputs.push_back(consumer);
    s.hasOffsetReaders |= n.kind == NodeKind::offset;
    if (!traces_.empty() && n.kind == NodeKind::direct) emitTrace(TraceEventKind::addEdge, consumer, source);
}
std::vector<Id> Graph::inputs(Id id) const {
    std::vector<Id> result;
    for (auto& e : node(id).inputs) result.push_back(e.source);
    return result;
}
}
