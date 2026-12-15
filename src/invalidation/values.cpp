// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  values.cpp
//  Created by erhusoft on 2026-12-13.

#include "subgraphs/graph.h"
namespace atg {
void Graph::invalidateValue(Id id) {
    auto& n = node(id);
    ++invalidationCount_;
    bool wasDirty = n.dirty;
    if (n.evaluate) n.bodyModified = true;
    n.dirty = true; n.force = true; n.selfModified = false;
    if (n.kind == NodeKind::direct && !n.evaluate) {
        ++n.version;
        ++changeCount_;
    } else if (!wasDirty && !traces_.empty() && n.kind == NodeKind::direct) {
        emitTrace(TraceEventKind::markDirty, id, {}, true);
    }
    markDirtyFlags(n.owner, n.flags); propagate(id);
}
void Graph::invalidateAllValues() {
    for (std::uint32_t i = 0; i < nodes_.size(); ++i) {
        if (nodes_.isLiveIndex(i) && nodes_.at(i).evaluate) {
            ++invalidationCount_;
            auto& n = nodes_.at(i);
            n.dirty = true; n.force = true; n.selfModified = false;
            markDirtyFlags(n.owner, n.flags);
        }
    }
}
}
