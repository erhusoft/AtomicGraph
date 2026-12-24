// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  flags.cpp
//  Created by erhusoft on 2026-12-13.

#include "subgraphs/graph.h"
namespace atg {
void Graph::addSummary(Id id, std::uint8_t flags) {
    std::vector<Id> stack{id};
    while (!stack.empty()) {
        auto next = stack.back(); stack.pop_back(); auto& sg = subgraph(next);
        if ((sg.summary & flags) == flags) continue;
        sg.summary |= flags;
        stack.insert(stack.end(), sg.parents.begin(), sg.parents.end());
    }
}
void Graph::markDirtyFlags(Id id, std::uint8_t flags) {
    auto& sg = subgraph(id);
    if ((sg.dirtyOwn & flags) == flags) return;
    sg.dirtyOwn |= flags;
    std::vector<Id> stack = sg.parents;
    while (!stack.empty()) {
        auto next = stack.back(); stack.pop_back(); auto& parent = subgraph(next);
        if ((parent.dirtyDescendant & flags) == flags) continue;
        parent.dirtyDescendant |= flags;
        stack.insert(stack.end(), parent.parents.begin(), parent.parents.end());
    }
}
void Graph::setFlags(Id id, std::uint8_t flags) {
    setFlags(id, flags, 0xFF);
}
void Graph::setFlags(Id id, std::uint8_t flags, std::uint8_t mask) {
    auto& n = node(id);
    std::uint8_t next = static_cast<std::uint8_t>((n.flags & ~mask) | (flags & mask));
    if (!n.flags != !next) n.listSequence = ++listCounter_;
    n.flags = next; addSummary(n.owner, next);
    if (n.dirty) markDirtyFlags(n.owner, next);
}
bool Graph::intersects(Id id, std::uint8_t flags) const {
    return isLive(id) && (subgraph(id).summary & flags);
}
bool Graph::isDirtySubgraph(Id id, std::uint8_t flags) const {
    if (!isValid(id)) return false;
    auto& sg = subgraph(id);
    return (sg.dirtyOwn | sg.dirtyDescendant) & flags;
}
}
