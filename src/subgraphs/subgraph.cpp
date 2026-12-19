// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  subgraph.cpp
//  Created by erhusoft on 2026-12-13.

#include "subgraphs/graph.h"
#include <algorithm>
#include <unordered_set>
namespace atg {
SubgraphLease::SubgraphLease(Graph& graph, Id parent) : graph_(&graph), id_(graph.makeSubgraph(parent)) {}
SubgraphLease& SubgraphLease::operator=(SubgraphLease&& other) noexcept {
    if (this != &other) {
        if (graph_ && id_ && !graph_->isInvalidated() && graph_->isLive(id_) && id_ != graph_->root())
            graph_->invalidate(id_);
        graph_ = std::exchange(other.graph_, nullptr);
        id_ = std::exchange(other.id_, {});
    }
    return *this;
}
SubgraphLease::~SubgraphLease() {
    if (graph_ && id_ && !graph_->isInvalidated() && graph_->isLive(id_) && id_ != graph_->root())
        graph_->invalidate(id_);
}
Id Graph::currentSubgraph() {
    auto& slot = threadCurrentSubgraph();
    if (!slot.graph || !slot.id) return {};
    if (slot.graph->isInvalidated() || !slot.graph->isValid(slot.id)) return {};
    return slot.id;
}
void Graph::setCurrentSubgraph(Id sg) {
    if (!sg || invalidated_ || !isValid(sg)) {
        threadCurrentSubgraph() = {};
        return;
    }
    threadCurrentSubgraph() = {this, sg};
}
void Graph::clearCurrentSubgraph() {
    threadCurrentSubgraph() = {};
}
Id Graph::requireCurrentSubgraph() const {
    auto& slot = threadCurrentSubgraph();
    if (slot.graph != this || !slot.id || invalidated_ || !isValid(slot.id))
        throw std::logic_error("No current subgraph");
    return slot.id;
}
Subgraph& Graph::subgraph(Id id) {
    if (!isLive(id)) throw std::invalid_argument("Dead or foreign subgraph");
    return *subgraphs_[id.index()].object;
}
const Subgraph& Graph::subgraph(Id id) const { return const_cast<Graph*>(this)->subgraph(id); }
bool Graph::isLive(Id id) const {
    return id && id.graph() == tag_ && id.index() < subgraphs_.size()
        && subgraphs_[id.index()].generation == id.generation() && subgraphs_[id.index()].object;
}
Id Graph::makeSubgraph(Id parent, std::optional<std::uint32_t> context) {
    if (!parent && root_) parent = root_;
    if (parent && !isValid(parent)) throw std::invalid_argument("Invalid parent");
    std::uint32_t index;
    if (freeSubgraphs_.empty()) {
        index = static_cast<std::uint32_t>(subgraphs_.size()); subgraphs_.emplace_back();
    } else { index = freeSubgraphs_.back(); freeSubgraphs_.pop_back(); }
    auto& slot = subgraphs_[index];
    auto id = Id::make(index, tag_, slot.generation);
    slot.object = std::make_unique<Subgraph>(); slot.object->id = id;
    slot.object->context = context.value_or(parent ? subgraph(parent).context : 1);
    if (root_) { ++liveSubgraphs_; ++createdSubgraphs_; }
    if (parent) addChild(parent, id);
    if (!traces_.empty()) emitTrace(TraceEventKind::createSubgraph, id, parent);
    if (traceTable_ && traceTable_->subgraphCreated) traceTable_->subgraphCreated(id);
    return id;
}
Id Graph::makeStandaloneSubgraph(std::optional<std::uint32_t> context, Id treeOwner) {
    if (treeOwner && !contains(treeOwner)) throw std::invalid_argument("Invalid tree owner attribute");
    std::uint32_t index;
    if (freeSubgraphs_.empty()) {
        index = static_cast<std::uint32_t>(subgraphs_.size()); subgraphs_.emplace_back();
    } else { index = freeSubgraphs_.back(); freeSubgraphs_.pop_back(); }
    auto& slot = subgraphs_[index];
    auto id = Id::make(index, tag_, slot.generation);
    slot.object = std::make_unique<Subgraph>(); slot.object->id = id;
    slot.object->context = context.value_or(1);
    slot.object->treeOwner = treeOwner;
    if (root_) { ++liveSubgraphs_; ++createdSubgraphs_; }
    if (!traces_.empty()) emitTrace(TraceEventKind::createSubgraph, id, {});
    if (traceTable_ && traceTable_->subgraphCreated) traceTable_->subgraphCreated(id);
    return id;
}
void Graph::addChild(Id parent, Id child, std::uint8_t tag) {
    auto& p = subgraph(parent); auto& c = subgraph(child);
    if (p.falling || c.falling) throw std::logic_error("Falling subgraph");
    if (parent == child) throw std::logic_error("Subgraph cycle");
    std::vector<Id> stack = c.children.empty() ? std::vector<Id>{} : std::vector<Id>{parent}; std::unordered_set<std::uint64_t> seen;
    while (!stack.empty()) {
        auto id = stack.back(); stack.pop_back();
        if (id == child) throw std::logic_error("Subgraph cycle");
        if (!seen.insert(id.raw()).second) continue;
        for (auto ancestor : subgraph(id).parents) stack.push_back(ancestor);
    }
    if (std::find(c.parents.begin(), c.parents.end(), parent) != c.parents.end())
        throw std::logic_error("Duplicate parent");
    p.children.emplace_back(child, static_cast<std::uint8_t>(tag & 3)); c.parents.push_back(parent);
    if (!traces_.empty()) emitTrace(TraceEventKind::addChild, parent, child);
    if (traceTable_ && traceTable_->subgraphAddChild) traceTable_->subgraphAddChild(parent, child);
    addSummary(parent, c.summary);
    auto dirty = static_cast<std::uint8_t>(c.dirtyOwn | c.dirtyDescendant);
    if ((p.dirtyDescendant & dirty) != dirty) {
        p.dirtyDescendant |= dirty;
        std::vector<Id> pending = p.parents;
        while (!pending.empty()) {
            auto ancestor = pending.back(); pending.pop_back();
            auto& a = subgraph(ancestor);
            if ((a.dirtyDescendant & dirty) == dirty) continue;
            a.dirtyDescendant |= dirty;
            pending.insert(pending.end(), a.parents.begin(), a.parents.end());
        }
    }
}
void Graph::removeChild(Id parent, Id child) {
    auto& p = subgraph(parent); auto& c = subgraph(child);
    auto i = std::find_if(p.children.begin(), p.children.end(),
                          [&](auto entry) { return entry.first == child; });
    if (i == p.children.end()) return;
    *i = p.children.back(); p.children.pop_back();
    std::erase(c.parents, parent);
    if (!traces_.empty()) emitTrace(TraceEventKind::removeChild, parent, child);
    if (traceTable_ && traceTable_->subgraphRemoveChild) traceTable_->subgraphRemoveChild(parent, child);
}
std::vector<std::pair<Id, std::uint8_t>> Graph::children(Id id) const {
    return subgraph(id).children;
}
Id Graph::makeSubgraphWithTreeOwner(Id ownerAttr, Id parent, std::optional<std::uint32_t> context) {
    auto sgId = makeSubgraph(parent, context);
    subgraph(sgId).treeOwner = ownerAttr;
    return sgId;
}
bool Graph::isAncestor(Id ancestor, Id descendant) const {
    if (!isLive(ancestor) || !isLive(descendant)) return false;
    if (ancestor == descendant) return true;
    std::vector<Id> stack{descendant};
    std::unordered_set<std::uint64_t> seen;
    while (!stack.empty()) {
        auto cur = stack.back();
        stack.pop_back();
        if (!seen.insert(cur.raw()).second) continue;
        const auto& parents = subgraph(cur).parents;
        for (auto p : parents) {
            if (p == ancestor) return true;
            if (isLive(p)) stack.push_back(p);
        }
    }
    return false;
}
Id Graph::parent(Id id, std::size_t index) const {
    const auto& parents = subgraph(id).parents;
    if (index >= parents.size()) throw std::out_of_range("Subgraph parent index out of range");
    return parents[index];
}
Id Graph::child(Id id, std::size_t index, std::uint8_t* tagOut) const {
    const auto& kids = subgraph(id).children;
    if (index >= kids.size()) throw std::out_of_range("Subgraph child index out of range");
    if (tagOut) *tagOut = kids[index].second;
    return kids[index].first;
}
}
