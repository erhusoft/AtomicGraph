// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  invalidate.cpp
//  Created by erhusoft on 2026-12-13.

#include "subgraphs/graph.h"
#include <algorithm>
#include <unordered_set>
namespace atg {
std::vector<Id> Graph::membersInRemovalOrder(Id owner) const {
    const auto& members = subgraph(owner).members;
    if (members.size() < 2) return members;
    struct Member {
        Id id;
        Id base;
        bool sourceInAnotherFallingSubgraph;
    };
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
        ordered.push_back({member, base, sourceInAnotherFallingSubgraph});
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
        return left.listSequence > right.listSequence;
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
    auto& observers = subgraph(id).observers;
    auto found = std::find_if(observers.begin(), observers.end(), [&](const auto& entry) { return entry.first == observerId; });
    if (found == observers.end()) return;
    // The last one takes its place. What goes may come back here, so it goes last.
    auto gone = std::exchange(*found, std::move(observers.back()));
    observers.pop_back();
}
void Graph::tellObservers(Id id) {
    auto observers = std::move(subgraph(id).observers);
    for (auto& entry : observers) std::exchange(entry.second, {})();
}
void Graph::traceEnd(Id id) {
    if (std::exchange(subgraph(id).invalidationTraced, true)) return;
    if (!traces_.empty()) emitTrace(TraceEventKind::invalidateSubgraph, id);
    if (traceTable_ && traceTable_->subgraphDestroy) traceTable_->subgraphDestroy(id);
}
void Graph::unlinkSubgraph(Id id) {
    auto& sg = subgraph(id);
    for (auto parent : std::exchange(sg.parents, {})) {
        if (isLive(parent)) std::erase_if(subgraph(parent).children, [&](const auto& c) { return c.first == id; });
    }
    for (auto [child, tag] : std::exchange(sg.children, {})) {
        (void)tag;
        if (isLive(child)) std::erase(subgraph(child).parents, id);
    }
}
void Graph::freeSubgraph(Id id) {
    auto& slot = subgraphs_[id.index()];
    if (auto hold = slot.object->hold) hold->graph_.store(nullptr, std::memory_order_release);
    slot.object.reset();
    if (id != root_ && liveSubgraphs_) --liveSubgraphs_;
    if (slot.generation == UINT16_MAX) { slot.generation = 0; return; }
    ++slot.generation;
    if (id != root_) freeSubgraphs_.push_back(id.index());
}
SubgraphHold* Graph::hold(Id id) {
    auto& sg = subgraph(id);
    if (sg.letGo) return nullptr;
    if (!sg.hold) return sg.hold = new SubgraphHold(*this, id);
    // The last one that had it may be letting it go in another thread.
    auto holders = sg.hold->holders_.load(std::memory_order_relaxed);
    while (holders && !sg.hold->holders_.compare_exchange_weak(holders, holders + 1, std::memory_order_relaxed)) {}
    return holders ? sg.hold : nullptr;
}
void Graph::letGo(SubgraphHold* hold) {
    if (hold->holders_.fetch_sub(1, std::memory_order_acq_rel) != 1) return;
    std::unique_ptr<SubgraphHold> last(hold);
    auto graph = last->graph_.load(std::memory_order_acquire);
    if (!graph) return;
    auto& sg = graph->subgraph(last->id_);
    sg.hold = nullptr;
    if (last->id_ == graph->root_) return;
    sg.letGo = true;
    graph->invalidate(last->id_);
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
    pendingInvalidations_.push_back(id);
    traceEnd(id);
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
            traceEnd(id);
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
        for (auto id : plan) tellObservers(id);
        // Who reads an attribute hears of its change even if it goes because of what its last value held.
        if (contains(writing_) && subgraph(node(writing_).owner).removing) propagate(std::exchange(writing_, {}));
        // Keep every node alive while disconnecting the removal closure.
        // Offset and indirect paths may still be traversed by later removals.
        std::vector<Id> gone;
        for (auto id : plan) {
            auto members = membersInRemovalOrder(id);
            for (auto member : members) disconnectNode(member);
            if (gone.empty()) gone = std::move(members);
            else gone.insert(gone.end(), members.begin(), members.end());
        }
        for (auto id : plan) subgraph(id).members.clear();
        for (auto member : gone) destroyNode(member);
        for (auto id : plan) { clearSubgraphTree(id); unlinkSubgraph(id); freeSubgraph(id); }
    }
}
void Graph::endDeferringInvalidation(bool wasDeferring) {
    if (!deferring_ || wasDeferring != (deferring_ > 1))
        throw std::logic_error("Unbalanced invalidation deferral");
    if (!--deferring_) { flushInvalidations(); collectCache(); }
}
void Graph::endAlone(Id id) {
    subgraph(id).falling = true;
    // The root is not one that somebody made.
    if (id != root_) traceEnd(id);
    tellObservers(id);
    // One of them may have ended what it is in.
    if (!isLive(id)) return;
    subgraph(id).removing = true;
    clearSubgraphTree(id);
    // Another one that ends because of what is let go here has nothing to do with this one any more.
    unlinkSubgraph(id);
    const auto members = membersInRemovalOrder(id);
    for (auto member : members) disconnectNode(member, true);
    subgraph(id).members.clear();
    for (auto member : members) destroyNode(member);
    freeSubgraph(id);
}
void Graph::invalidate() {
    if (invalidated_ || ending_) return;
    if (updating_) throw std::logic_error("Cannot invalidate graph during update");
    // Nothing makes the end of the whole graph wait.
    deferring_ = 0;
    suspended_.clear();
    auto rest = [&] {
        std::vector<Id> live;
        for (auto& slot : subgraphs_) if (slot.object && slot.object->id != root_) live.push_back(slot.object->id);
        sortSubgraphsForInvalidation(live);
        return live;
    };
    if (invalidating_) {
        // Who is told of the end of a subgraph asks for it, and the others go right after that one.
        for (auto id : rest()) if (isLive(id)) invalidate(id);
    } else {
        ending_ = true;
        struct Reset { bool& flag; ~Reset() { flag = false; } } reset{ending_};
        // Those that wait go in their turn. Each one goes with who observes it and with what is in it before the next one, so
        // the others are still there for them.
        pendingInvalidations_.clear();
        for (auto live = rest(); !live.empty(); live = rest()) for (auto id : live) if (isLive(id)) endAlone(id);
    }
    if (isLive(root_)) endAlone(root_);
    invalidated_ = true;
}
}
