// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  changes.cpp
//  Created by erhusoft on 2026-12-13.

#include "subgraphs/graph.h"
#include <algorithm>
#include <deque>
namespace atg {
void Graph::recordViewChanges(Id id, const std::any& before) {
    const auto& outputs = node(id).outputs;
    if (std::none_of(outputs.begin(), outputs.end(), [&](Id out) { return node(out).kind != NodeKind::direct; })) return;
    /// A view and the values of its source, before and now.
    struct Seen {
        Id view;
        const std::any* before;
        const std::any* now;
        /// Whether its source shows all of what changed.
        bool isWhole;
    };
    std::vector<Seen> pending;
    // Parts of the values, where they stay while those inside of them are looked at.
    std::deque<std::any> places;
    const auto add = [&](Id source, const std::any* before, const std::any* now, bool isWhole) {
        for (auto out : node(source).outputs)
            if (node(out).kind != NodeKind::direct && node(out).source == source)
                pending.push_back({out, before, now, isWhole});
    };
    add(id, &before, &node(id).value, true);
    while (!pending.empty()) {
        auto [view, whole, wholeNow, isWhole] = pending.back(); pending.pop_back();
        auto& n = node(view);
        auto& projection = *n.projection;
        isWhole &= projection.fullRange;
        bool hasReaders = false, hasViews = false;
        for (auto out : n.outputs) (node(out).kind == NodeKind::direct ? hasReaders : hasViews) = true;
        // All of a value that changed is another one. So is, for those who read it later, what nobody has read yet.
        const bool isCompared = !isWhole && !projection.hasChanged && hasReaders && whole->has_value();
        const auto* part = whole;
        const auto* partNow = wholeNow;
        if (projection.taker() && (isCompared || hasViews)) {
            if (whole->has_value()) part = &projection.of(*whole, places.emplace_back());
            partNow = &projection.of(*wholeNow, places.emplace_back());
        }
        if (!isCompared || !n.equal(*part, *partNow)) {
            ++n.version;
            projection.hasChanged = true;
            markDirectOutputsPending(view);
        }
        if (hasViews) add(view, part, partNow, isWhole);
    }
}
}
