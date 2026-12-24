// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  invalidate.cpp
//  Created by erhusoft on 2026-12-13.

#include "subgraphs/graph.h"
#include <algorithm>
#include <unordered_map>
#include <unordered_set>
namespace atg {
std::vector<Id> Graph::membersInDisconnectOrder(Id owner) const {
    const auto& members = subgraph(owner).members;
    if (members.size() < 2) return members;
    struct Member {
        Id id;
        Id base;
        std::size_t baseIndex;
        bool sourceInAnotherFallingSubgraph;
    };
    std::unordered_map<std::uint64_t, std::size_t> memberIndices;
    memberIndices.reserve(members.size());
    for (std::size_t i = 0; i < members.size(); ++i) memberIndices.emplace(members[i].raw(), i);

    std::vector<Member> ordered;
    ordered.reserve(members.size());
    for (auto member : members) {
        auto base = member;
        for (;;) {
            const auto& projection = node(base);
            if (projection.kind != NodeKind::offset || !contains(projection.source)
                || node(projection.source).owner != owner) break;
            base = projection.source;
        }
        const auto& attribute = node(base);
        const bool sourceInAnotherFallingSubgraph = attribute.kind == NodeKind::offset
            && contains(attribute.source) && subgraph(node(attribute.source).owner).falling;
        ordered.push_back({member, base, memberIndices.at(base.raw()), sourceInAnotherFallingSubgraph});
    }

    // Visit newer pages first and flagged attributes before the other members of that page.
    // Keep each base and its local projections together. Process offsets into another
    // falling subgraph after the local groups so that producer cleanup can reach them.
    std::stable_sort(ordered.begin(), ordered.end(), [&](const Member& a, const Member& b) {
        if (a.sourceInAnotherFallingSubgraph != b.sourceInAnotherFallingSubgraph)
            return !a.sourceInAnotherFallingSubgraph;
        const auto& left = node(a.base);
        const auto& right = node(b.base);
        if (left.reservation.local != right.reservation.local)
            return left.reservation.local > right.reservation.local;
        if ((left.flags != 0) != (right.flags != 0)) return left.flags != 0;
        if (a.base == b.base) return a.id == a.base && b.id != b.base;
        if (left.flags && left.flagSequence != right.flagSequence) return left.flagSequence > right.flagSequence;
        return a.baseIndex > b.baseIndex;
    });
    std::vector<Id> result;
    result.reserve(ordered.size());
    for (const auto& member : ordered) result.push_back(member.id);
    return result;
}

ObserverId Graph::onInvalidate(Id id, std::function<void()> callback) {
    auto& sg = subgraph(id);
    if (sg.falling) throw std::logic_error("Falling subgraph");
    if (!sg.hasObserverSlot) {
        // Keep the observer slot reserved until subgraph invalidation.
        sg.zone.allocate(24, 8);
        sg.hasObserverSlot = true;
    }
    auto observerId = nextObserverId_++;
    sg.observers.emplace_back(observerId, std::move(callback));
    return observerId;
}
void Graph::removeObserver(Id id, ObserverId observerId) {
    if (!isLive(id)) return;
    auto& obs = subgraph(id).observers;
    std::erase_if(obs, [&](const auto& entry) { return entry.first == observerId; });
}
void Graph::invalidate(Id id) {
    if (id == root_) throw std::logic_error("Cannot invalidate root subgraph");
    if (!isLive(id) || subgraph(id).falling) return;
    ++invalidationCount_;
    auto parents = subgraph(id).parents;
    for (auto parent : parents) {
        if (isLive(parent)) {
            // Native removes a child by moving the parent's last child into its slot.
            auto& siblings = subgraph(parent).children;
            auto slot = std::find_if(siblings.begin(), siblings.end(), [&](const auto& c) { return c.first == id; });
            if (slot != siblings.end()) { *slot = siblings.back(); siblings.pop_back(); }
        }
        std::erase(subgraph(id).parents, parent);
    }
    subgraph(id).falling = true;
    subgraph(id).invalidationTraced = true;
    pendingInvalidations_.push_back(id);
    if (!traces_.empty()) emitTrace(TraceEventKind::invalidateSubgraph, id);
    if (traceTable_ && traceTable_->subgraphDestroy) traceTable_->subgraphDestroy(id);
    if (!insideUpdate() && !deferring_ && !invalidating_) { flushInvalidations(); collectCache(); }
}
void Graph::flushInvalidations() {
    if (insideUpdate() || deferring_ || invalidating_) return;
    invalidating_ = true;
    struct Reset { bool& flag; ~Reset() { flag = false; } } reset{invalidating_};
    while (!pendingInvalidations_.empty()) {
        auto root = pendingInvalidations_.back(); pendingInvalidations_.pop_back();
        if (!isLive(root)) continue;
        std::vector<Id> stack, plan;
        std::unordered_set<std::uint64_t> seen;
        auto context = subgraph(root).context;
        // Native marks and traces a subgraph when it discovers it, walking each child list in order;
        // the removal plan keeps the order in which subgraphs leave the stack.
        auto schedule = [&](Id id) {
            if (!seen.insert(id.raw()).second) return;
            auto& sg = subgraph(id); sg.falling = true; sg.removing = true;
            if (!sg.invalidationTraced) {
                sg.invalidationTraced = true;
                if (!traces_.empty()) emitTrace(TraceEventKind::invalidateSubgraph, id);
                if (traceTable_ && traceTable_->subgraphDestroy) traceTable_->subgraphDestroy(id);
            }
            stack.push_back(id);
        };
        schedule(root);
        while (!stack.empty()) {
            auto next = stack.back(); stack.pop_back();
            plan.push_back(next);
            auto children = subgraph(next).children;
            for (auto [child, tag] : children) {
                (void)tag;
                if (subgraph(child).context != context) continue;
                auto parents = subgraph(child).parents;
                for (auto parent : parents) if (parent != next) removeChild(parent, child);
                schedule(child);
            }
        }
        // Every notice sees every value in this invalidation closure still alive.
        for (auto id : plan) {
            auto observers = std::move(subgraph(id).observers);
            for (auto& [obsId, callback] : observers) { (void)obsId; callback(); }
        }
        // Keep every node alive while disconnecting the removal closure.
        // Offset and indirect paths may still be traversed by later removals.
        for (auto id : plan) {
            for (auto member : membersInDisconnectOrder(id)) disconnectNode(member);
        }
        for (auto id : plan) {
            auto members = std::exchange(subgraph(id).members, {});
            for (auto member : members) destroyNode(member);
        }
        for (auto i = plan.begin(); i != plan.end(); ++i) {
            clearSubgraphTree(*i);
            auto& sg = subgraph(*i);
            for (auto parent : sg.parents) {
                if (isLive(parent)) {
                    std::erase_if(subgraph(parent).children, [&](const auto& c) { return c.first == *i; });
                }
            }
            sg.parents.clear();
            for (auto [child, tag] : sg.children) {
                (void)tag;
                if (isLive(child)) std::erase(subgraph(child).parents, *i);
            }
            sg.children.clear();
            auto& slot = subgraphs_[i->index()]; slot.object.reset();
            if (*i != root_ && liveSubgraphs_) --liveSubgraphs_;
            if (slot.generation != UINT16_MAX) {
                ++slot.generation; freeSubgraphs_.push_back(i->index());
            } else slot.generation = 0;
        }
    }
}
void Graph::endDeferringInvalidation(bool wasDeferring) {
    if (!deferring_ || wasDeferring != (deferring_ > 1))
        throw std::logic_error("Unbalanced invalidation deferral");
    if (!--deferring_) { flushInvalidations(); collectCache(); }
}
void Graph::invalidate() {
    if (invalidated_) return;
    if (updating_) throw std::logic_error("Cannot invalidate graph during update");
    // Nothing makes the end of the whole graph wait.
    deferring_ = 0;
    suspended_.clear();
    flushInvalidations();
    std::vector<Id> live;
    for (auto& slot : subgraphs_) {
        if (slot.object && slot.object->id != root_) live.push_back(slot.object->id);
    }
    sortSubgraphsForInvalidation(live);
    {
        bool wasDeferring = beginDeferringInvalidation();
        struct DeferGuard {
            Graph* g;
            bool was;
            ~DeferGuard() { g->endDeferringInvalidation(was); }
        } guard{this, wasDeferring};
        for (auto id : live) {
            if (isLive(id) && !subgraph(id).falling) invalidate(id);
        }
    }
    if (isLive(root_)) {
        clearSubgraphTree(root_);
        auto observers = std::move(subgraph(root_).observers);
        for (auto& [obsId, callback] : observers) { (void)obsId; callback(); }
        auto members = std::exchange(subgraph(root_).members, {});
        for (auto member : members) freeNode(member);
        auto& slot = subgraphs_[root_.index()];
        slot.object.reset();
        if (slot.generation != UINT16_MAX) ++slot.generation;
        else slot.generation = 0;
    }
    invalidated_ = true;
}
}
