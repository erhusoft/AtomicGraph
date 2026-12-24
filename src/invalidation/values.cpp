// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  values.cpp
//  Created by erhusoft on 2026-12-13.

#include "subgraphs/graph.h"
namespace atg {
void Graph::invalidateValue(Id id, bool again) {
    auto& n = node(id);
    ++invalidationCount_;
    bool wasDirty = n.dirty;
    if (n.evaluate) n.bodyModified = true;
    n.dirty = true; n.force = true; n.selfModified = false;
    if (n.kind == NodeKind::direct && !n.evaluate) {
        ++n.version;
        ++changeCount_;
        // With no value before, all that is seen of it is another one.
        recordViewChanges(id, {});
        if (traceTable_ && traceTable_->nodeMarkValue) traceTable_->nodeMarkValue(id);
    } else {
        if (!wasDirty && !traces_.empty() && n.kind == NodeKind::direct) {
            emitTrace(TraceEventKind::markDirty, id, {}, true);
        }
        // Native only reports setDirty/setPending for rule attributes holding a value.
        if (traceTable_ && n.evaluate && n.value.has_value()) {
            if (traceTable_->nodeSetDirty) traceTable_->nodeSetDirty(id, true);
            if (traceTable_->nodeSetPending) traceTable_->nodeSetPending(id, true);
        }
    }
    markDirtyFlags(n.owner, n.flags);
    if (again || !wasDirty) propagate(id);
}
void Graph::invalidateAllValues() {
    for (std::uint32_t i = 0; i < nodes_.size(); ++i) {
        if (!nodes_.isLiveIndex(i)) continue;
        auto& n = nodes_.at(i);
        // A write stops at a rule that is out of date, so it will not get to the views of one: they have to look.
        if (n.kind != NodeKind::direct) { n.pendingView = true; continue; }
        for (auto& e : n.inputs) e.changed = true;
        if (!n.evaluate) continue;
        ++invalidationCount_;
        n.dirty = true; n.force = true; n.selfModified = false;
        markDirtyFlags(n.owner, n.flags);
    }
}
}
