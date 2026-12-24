// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  traversal.cpp
//  Created by erhusoft on 2026-12-13.

#include "subgraphs/graph.h"
#include <algorithm>
#include <unordered_set>
namespace atg {
std::vector<Id> Graph::flaggedMembers(Id owner, std::uint8_t flags, bool onlyDirty) const {
    const auto& members = subgraph(owner).members;
    std::vector<Id> result;
    for (auto id = members.rbegin(); id != members.rend(); ++id) {
        const auto& member = node(*id);
        if ((member.flags & flags) && (member.dirty || !onlyDirty)) result.push_back(*id);
    }
    const auto goesBefore = [&](Id a, Id b) {
        const auto& first = node(a); const auto& second = node(b);
        if (first.reservation.local != second.reservation.local)
            return first.reservation.local > second.reservation.local;
        return first.listSequence > second.listSequence;
    };
    // They are in order already unless the flags were given in another one than that of creation.
    if (!std::is_sorted(result.begin(), result.end(), goesBefore)) std::sort(result.begin(), result.end(), goesBefore);
    return result;
}
void Graph::forEach(Id root, std::uint8_t flags, const std::function<void(Id)>& body) {
    if (!isValid(root) || !intersects(root, flags)) return;
    auto defer = beginDeferringInvalidation();
    try {
        auto context = subgraph(root).context;
        std::vector<Id> stack{root}; std::unordered_set<std::uint64_t> visited;
        while (!stack.empty()) {
            auto next = stack.back(); stack.pop_back();
            if (!isValid(next) || subgraph(next).context != context || !visited.insert(next.raw()).second)
                continue;
            auto& sg = subgraph(next);
            for (auto id : flaggedMembers(next, flags)) if (contains(id) && (node(id).flags & flags)) body(id);
            for (auto [child, tag] : sg.children) { (void)tag; stack.push_back(child); }
        }
    } catch (...) { endDeferringInvalidation(defer); throw; }
    endDeferringInvalidation(defer);
}
namespace {
/// A subgraph that waits for its turn in a pass. The pass is one more of those who hold it, if somebody does.
class Waiting {
public:
    Waiting(Id id, SubgraphHold* hold) : id(id), hold_(hold) {}
    Waiting(Waiting&& other) noexcept : id(other.id), hold_(std::exchange(other.hold_, nullptr)) {}
    Waiting& operator=(Waiting&&) = delete;
    ~Waiting() {
        try { letGo(); } catch (...) { /* The pass is already failing. */ }
    }
    void letGo() { if (auto hold = std::exchange(hold_, nullptr)) Graph::letGo(hold); }
    const Id id;
private:
    SubgraphHold* hold_;
};
}
void Graph::updateSubgraph(Id root, std::uint8_t flags) {
    // What a pass brings up to date is not an input of the rule that asks for it.
    if (updating_) return withoutUpdate([&] { updateSubgraph(root, flags); });
    if (isValid(root)) drainUpdateCallbacks();
    std::vector<Waiting> stack;
    const auto wait = [&](Id id) { stack.emplace_back(id, subgraph(id).hold ? hold(id) : nullptr); };
    bool beganSubgraphUpdate = false, beganTransaction = insideUpdate();
    if (isDirtySubgraph(root, flags)) {
        if (!traces_.empty()) emitTrace(TraceEventKind::beginUpdateSubgraph, root, {}, false, std::to_string(flags));
        if (traceTable_ && traceTable_->beginSubgraphUpdate) traceTable_->beginSubgraphUpdate(root, flags);
        beganSubgraphUpdate = true;
        wait(root);
    }
    std::unordered_set<std::uint64_t> scheduled;
    while (!stack.empty()) {
        auto turn = std::move(stack.back()); stack.pop_back();
        const auto next = turn.id;
        if (!isValid(next) || !scheduled.insert(next.raw()).second) continue;
        auto& sg = subgraph(next);
        while (isValid(next) && (sg.dirtyOwn & flags)) {
            sg.dirtyOwn &= ~flags;
            // One that loses its flags meanwhile still has its turn. One that gets them, or that was up to date, waits
            // for the next round.
            for (auto id : flaggedMembers(next, flags, true)) {
                if (!isValid(next)) break;
                if (!contains(id) || !node(id).dirty) continue;
                if (!std::exchange(beganTransaction, true)) ++transactionCount_;
                update(id);
            }
        }
        if (isValid(next) && (sg.dirtyDescendant & flags)) {
            sg.dirtyDescendant &= ~flags;
            for (auto [child, tag] : sg.children) {
                (void)tag; if (isDirtySubgraph(child, flags)) wait(child);
            }
        }
        // Native keeps invalidating attributes available until this subgraph's update ends.
        flushInvalidations();
        turn.letGo();
    }
    flushInvalidations(); collectCache();
    if (beganSubgraphUpdate && traceTable_ && traceTable_->endSubgraphUpdate) traceTable_->endSubgraphUpdate(root);
}
}
