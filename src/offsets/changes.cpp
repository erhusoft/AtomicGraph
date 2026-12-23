// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  changes.cpp
//  Created by erhusoft on 2026-12-13.

#include "subgraphs/graph.h"
namespace atg {
void Graph::recordViewChanges(Id id) {
    std::vector<Id> stack;
    for (auto out : node(id).outputs) if (node(out).kind != NodeKind::direct) stack.push_back(out);
    while (!stack.empty()) {
        auto next = stack.back(); stack.pop_back();
        auto& n = node(next);
        if (!contains(n.source)) continue;
        auto& value = node(n.source).seen();
        if (!value.has_value()) continue;
        auto& projection = *n.projection;
        auto projected = projection.project(value);
        projection.sticky |= projection.observed.has_value() && !n.equal(projection.observed, projected);
        projection.observed = std::move(projected);
        for (auto out : n.outputs) if (node(out).kind != NodeKind::direct) stack.push_back(out);
    }
}
}
