// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  graph.cpp
//  Created by erhusoft on 2026-12-13.

#include "subgraphs/graph.h"
#include <algorithm>
#include <atomic>
#include <deque>
#include <unordered_set>
namespace atg {
namespace {
std::uint64_t nextGlobalCounterId() {
    static std::atomic<std::uint64_t> next{1};
    return next.fetch_add(1, std::memory_order_relaxed);
}
}
Graph::Graph() {
    graphCounterID_ = nextGlobalCounterId();
    contextCounterID_ = nextGlobalCounterId();
    defaultContext_.reset(new GraphContext(*this, contextCounterID_, graphCounterID_, 1));
    root_ = makeSubgraph();
}
Graph::~Graph() {
    if (defaultContext_) defaultContext_->graph_ = nullptr;
    for (auto& w : sharedContexts_) if (auto ctx = w.lock()) ctx->graph_ = nullptr;
    auto& slot = threadCurrentSubgraph();
    if (slot.graph == this) slot = {};
}

GraphContext& Graph::defaultContext() {
    if (invalidated_) throw std::logic_error("Graph invalidated");
    return *defaultContext_;
}

std::shared_ptr<GraphContext> Graph::makeSharedContext() {
    if (invalidated_) throw std::logic_error("Graph invalidated");
    auto ctxId = nextGlobalCounterId();
    auto sgCtx = nextSubgraphContext_++;
    std::shared_ptr<GraphContext> ctx(new GraphContext(*this, ctxId, graphCounterID_, sgCtx));
    sharedContexts_.push_back(ctx);
    return ctx;
}

bool Graph::beginTransaction() {
    // What is read while an update is left aside belongs to it.
    if (insideUpdate()) return false;
    ++transactionCount_;
    if (!needsUpdate_) return false;
    needsUpdate_ = false;
    clearContextNeedsUpdate();
    drainUpdateCallbacks();
    return true;
}

void Graph::drainUpdateCallbacks() {
    if (insideUpdate() || inUpdateCallback_) return;
    inUpdateCallback_ = true;
    struct Guard { bool& flag; ~Guard() { flag = false; } } guard{inUpdateCallback_};
    struct PendingCallback {
        std::optional<std::uint64_t> orderKey;
        std::function<void()> run;
    };
    for (int iter = 0; iter < 1024; ++iter) {
        std::vector<PendingCallback> toRun;
        bool firedAny = false;
        bool hasRecordedOrder = false;
        auto enqueue = [&](GraphContext& ctx) {
            ctx.needsUpdate_ = false;
            ctx.counterNeedsUpdate_ = false;
            firedAny = true;
            if (!ctx.updateCallback_) return;
            hasRecordedOrder |= ctx.updateCallbackOrderKey_.has_value();
            toRun.push_back({ctx.updateCallbackOrderKey_, ctx.updateCallback_});
        };
        if (defaultContext_ && defaultContext_->needsUpdate_) enqueue(*defaultContext_);
        std::erase_if(sharedContexts_, [&](const std::weak_ptr<GraphContext>& w) {
            auto ctx = w.lock();
            if (!ctx) return true;
            if (!ctx->invalidated_ && ctx->needsUpdate_) enqueue(*ctx);
            return false;
        });
        if (!firedAny) break;
        needsUpdate_ = false;
        if (hasRecordedOrder) {
            std::stable_sort(toRun.begin(), toRun.end(), [](const auto& a, const auto& b) {
                return a.orderKey && (!b.orderKey || *a.orderKey < *b.orderKey);
            });
        }
        for (auto& cb : toRun) cb.run();
    }
}

void Graph::clearContextNeedsUpdate() {
    if (defaultContext_) defaultContext_->counterNeedsUpdate_ = false;
    for (auto& w : sharedContexts_) if (auto ctx = w.lock()) ctx->counterNeedsUpdate_ = false;
}

bool Graph::isContextUpdating(std::uint32_t sgContext) const {
    auto belongs = [&](Id reader) {
        if (!reader || !contains(reader)) return false;
        auto ownerId = node(reader).owner;
        return isLive(ownerId) && subgraph(ownerId).context == sgContext;
    };
    return (updating_ && belongs(evaluating_)) || std::any_of(suspended_.begin(), suspended_.end(), belongs);
}

void Graph::sortSubgraphsForInvalidation(std::vector<Id>& ids) const {
    std::sort(ids.begin(), ids.end(), [&](Id left, Id right) {
        auto leftKey = subgraph(left).invalidationOrderKey.value_or(left.index());
        auto rightKey = subgraph(right).invalidationOrderKey.value_or(right.index());
        return leftKey != rightKey ? leftKey < rightKey : left.index() < right.index();
    });
}

void Graph::invalidateContext(std::uint32_t sgContext) {
    if (invalidated_) return;
    std::vector<Id> targets;
    for (auto& slot : subgraphs_) {
        if (slot.object && slot.object->id != root_ && slot.object->context == sgContext && !slot.object->falling)
            targets.push_back(slot.object->id);
    }
    sortSubgraphsForInvalidation(targets);
    // Defer subgraph invalidation until the batch has finished.
    bool wasDeferring = beginDeferringInvalidation();
    struct DeferGuard {
        Graph* g;
        bool was;
        ~DeferGuard() { g->endDeferringInvalidation(was); }
    } guard{this, wasDeferring};
    for (auto id : targets) {
        if (isLive(id) && !subgraph(id).falling) invalidate(id);
    }
}

void Graph::notifyCrossContextInvalidation(Id source, Id consumer) {
    if (!source || !contains(consumer)) return;
    auto sourceContext = subgraph(node(source).owner).context;
    auto targetContext = subgraph(node(consumer).owner).context;
    if (targetContext == sourceContext) return;
    auto deliver = [&](GraphContext& ctx) {
        if (ctx.invalidated_ || !ctx.invalidationCallback_) return;
        if (ctx.lastInvalidationEpoch_ == invalidationNotifyEpoch_) return;
        ctx.lastInvalidationEpoch_ = invalidationNotifyEpoch_;
        if (traceTable_ && traceTable_->beginGraphInvalidation) traceTable_->beginGraphInvalidation(source);
        ctx.invalidationCallback_(source);
        if (traceTable_ && traceTable_->endGraphInvalidation) traceTable_->endGraphInvalidation(source);
    };
    if (defaultContext_ && defaultContext_->subgraphContext_ == targetContext) {
        deliver(*defaultContext_);
        return;
    }
    for (auto& w : sharedContexts_) {
        if (auto ctx = w.lock()) {
            if (ctx->subgraphContext_ == targetContext) {
                deliver(*ctx);
                return;
            }
        }
    }
}

Node& Graph::node(Id id) {
    if (!contains(id)) throw std::invalid_argument("Dead or foreign attribute");
    return nodes_.at(id.index());
}
const Node& Graph::node(Id id) const { return const_cast<Graph*>(this)->node(id); }
bool Graph::contains(Id id) const {
    return nodes_.contains(id, tag_);
}
Id Graph::createNode(Id owner, Layout body, Layout value, bool allocateValue, std::size_t header) {
    auto& sg = subgraph(owner);
    if (sg.falling) throw std::logic_error("Cannot create in falling subgraph");
    if (!body.alignment || (body.alignment & (body.alignment - 1)))
        throw std::invalid_argument("Invalid body layout");
    if (recycling_) {
        auto id = std::exchange(recycling_, {});
        auto& n = node(id);
        if (n.owner != owner) throw std::logic_error("Recycled node has wrong owner");
        if (n.extras) n.extras->body.reset(); n.evaluate = {}; n.force = true; n.dirty = true; n.reused = true;
        return id;
    }
    body = body.reservation(); value = value.reservation();
    const std::size_t mask = body.alignment - 1;
    auto reserved = sg.zone.allocate(((header + mask) & ~mask) + body.size,
                                     std::max<std::size_t>(body.alignment, 4));
    auto valueBlock = allocateValue ? sg.zone.allocate(value.size, value.alignment) : Block{};
    auto [id, n] = nodes_.allocate(tag_);
    n.owner = owner; n.reservation = reserved; n.valueReservation = valueBlock;
    sg.members.push_back(id); ++nodeCount_; ++createdNodeCount_;
    if (shouldRecordTree_ && !sg.treeStack.empty()) {
        treeElements_.at(sg.treeStack.back()).nodes.push_back(id);
    }
    return id;
}

bool Graph::isRuleBacked(Id id) const {
    auto cur = id;
    while (contains(cur)) {
        auto& n = node(cur);
        if (n.kind == NodeKind::direct) return static_cast<bool>(n.evaluate);
        if (!n.source) return false;
        cur = n.source;
    }
    return false;
}

bool Graph::hasLiveTerminal(Id id) const {
    auto cur = id;
    while (contains(cur)) {
        auto& n = node(cur);
        if (n.kind == NodeKind::direct) return true;
        if (!n.source) return false;
        cur = n.source;
    }
    return false;
}

ValueState Graph::valueState(Id id) const {
    auto& n = node(id);
    ValueState s = ValueState::none;
    if (n.dirty) s = s | ValueState::dirty;
    if (n.force) s = s | ValueState::pending;
    if (n.value.has_value()) s = s | ValueState::valueExists;
    if (n.mainThreadDirty) s = s | ValueState::mainThread;
    if (n.mainRef) s = s | ValueState::mainRef;
    if (n.requiresMainThread) s = s | ValueState::requiresMainThread;
    if (n.selfModified) s = s | ValueState::selfModified;
    return s;
}

std::uint64_t Graph::counter(CounterQueryType query) const {
    if (invalidated_) throw std::logic_error("Graph invalidated");
    switch (query) {
    case CounterQueryType::nodes: return nodeCount_ - liveIndirectNodes_;
    case CounterQueryType::transactions: return transactionCount_;
    case CounterQueryType::updates: return updateCount_;
    case CounterQueryType::changes: return changeCount_;
    case CounterQueryType::createdNodes: return createdNodeCount_ - createdIndirectNodes_;
    case CounterQueryType::subgraphs: return liveSubgraphs_;
    case CounterQueryType::createdSubgraphs: return createdSubgraphs_;
    case CounterQueryType::contextID: return contextCounterID_;
    case CounterQueryType::graphID: return graphCounterID_;
    case CounterQueryType::contextThreadUpdating:
        return defaultContext_ && isContextUpdating(defaultContext_->subgraphContext_) ? 1 : 0;
    case CounterQueryType::threadUpdating: return insideUpdate() ? 1 : 0;
    case CounterQueryType::contextNeedsUpdate: return needsUpdate_ ? 1 : 0;
    case CounterQueryType::needsUpdate: return needsUpdate_ ? 1 : 0;
    case CounterQueryType::mainThreadUpdates: return updateCount_ + mainHandlerPasses_;
    case CounterQueryType::edges: {
        std::uint64_t count = 0;
        for (std::uint32_t i = 0; i < nodes_.size(); ++i)
            if (nodes_.isLiveIndex(i)) count += nodes_.at(i).inputs.size();
        return count;
    }
    case CounterQueryType::invalidations: return invalidationCount_;
    }
    return 0;
}

bool Graph::hasDeadlinePassed() {
    if (!deadline_) return false;
    bool passed = std::chrono::steady_clock::now() > *deadline_;
    if (passed && !traces_.empty()) emitTrace(TraceEventKind::passedDeadline);
    if (passed && traceTable_ && traceTable_->passedDeadline) traceTable_->passedDeadline();
    return passed;
}

void Graph::cancelUpdateIfNeeded() {
    if (!updating_) throw std::logic_error("No active update");
    if (hasDeadlinePassed()) cancelUpdate();
}

void Graph::prefetchValue(Id id) {
    if (invalidated_) throw std::logic_error("Graph invalidated");
    if (updating_) throw std::logic_error("Use co_await Context::read inside rules");
    auto& n = node(id);
    if (n.kind == NodeKind::direct && !n.evaluate && !n.value.has_value())
        throw std::logic_error("External attribute has no value");
    if (n.dirty || n.pendingView || !n.value.has_value()) update(id);
}

void Graph::prepareExternalRead(Id id) {
    if (invalidated_) throw std::logic_error("Graph invalidated");
    if (updating_) throw std::logic_error("Use co_await Context::read inside rules");
    noteExternalRead();
    const auto& n = node(id);
    if (n.kind == NodeKind::direct ? static_cast<bool>(n.evaluate) : isRuleBacked(id)) beginTransaction();
    prefetchValue(id);
}

ObserverId Graph::onValueChanged(Id id, std::function<void()> callback) {
    auto& n = node(id);
    auto obsId = nextObserverId_++;
    n.more().observers.emplace_back(obsId, std::move(callback));
    return obsId;
}

void Graph::removeValueObserver(Id id, ObserverId observerId) {
    if (!contains(id)) return;
    auto& extras = node(id).extras;
    if (extras) std::erase_if(extras->observers, [&](const auto& entry) { return entry.first == observerId; });
}

void Graph::validate(Id id) const {
    if (invalidated_) throw std::logic_error("Graph invalidated");
    if (!contains(id)) throw std::logic_error("Invalid or dead attribute");
    const auto& n = node(id);
    if (!isLive(n.owner)) throw std::logic_error("Attribute owner subgraph is dead");
}

void Graph::mutateBody(Id id, const std::function<void(std::any&)>& mutator, bool invalidating) {
    if (invalidated_) throw std::logic_error("Graph invalidated");
    auto& n = node(id);
    if (traceTable_ && traceTable_->beginModifyNode) traceTable_->beginModifyNode(id);
    mutator(n.more().body);
    if (!traces_.empty()) emitTrace(TraceEventKind::mutateBody, id);
    if (traceTable_ && traceTable_->endModifyNode) traceTable_->endModifyNode(id);
    if (invalidating) {
        bool wasDirty = n.dirty;
        n.dirty = true;
        n.force = true;
        n.bodyModified = true;
        if (!wasDirty && n.evaluate && !traces_.empty()) emitTrace(TraceEventKind::markDirty, id, {}, true);
        markDirtyFlags(n.owner, n.flags);
        propagate(id);
    }
}

// Projection and indirect attributes resolve to their backing attribute, transitively,
// before a search visits them. An indirect without a source resolves to itself.
Id Graph::resolveForSearch(Id id) const {
    while (contains(id)) {
        const auto& n = nodes_.at(id.index());
        if (n.kind == NodeKind::direct) return id;
        if (!n.source || !contains(n.source) || n.source == id) return id;
        id = n.source;
    }
    return id;
}

bool Graph::breadthFirstSearch(Id start, std::uint32_t options, const std::function<bool(Id)>& predicate) {
    if (invalidated_) throw std::logic_error("Graph invalidated");
    if (!start || !contains(start)) throw std::invalid_argument("Invalid attribute for breadthFirstSearch");
    const Id resolved = resolveForSearch(start);
    if (!resolved || !contains(resolved)) return false;
    const auto epoch = nodes_.nextVisitEpoch();
    nodes_.markVisited(resolved.index(), epoch);
    std::deque<Id> queue{resolved};
    while (!queue.empty()) {
        const Id candidate = queue.front();
        queue.pop_front();
        if (!contains(candidate)) continue;
        const auto& node = nodes_.at(candidate.index());
        if (node.kind != NodeKind::indirect && predicate(candidate)) return true;
        const auto candidateContext = subgraph(node.owner).context;
        auto enqueue = [&](Id neighbor) {
            if (!neighbor || !contains(neighbor)) return;
            if (!(options & traverseGraphContexts) && subgraph(nodes_.at(neighbor.index()).owner).context != candidateContext)
                return;
            if (!nodes_.markVisited(neighbor.index(), epoch)) return;
            queue.push_back(neighbor);
        };
        if (options & searchInputs) {
            if (node.kind == NodeKind::indirect) {
                enqueue(resolveForSearch(node.source));
            } else {
                for (const auto& edge : node.inputs) enqueue(resolveForSearch(edge.source));
            }
        }
        if (options & searchOutputs) {
            for (const auto& reader : node.outputs) enqueue(reader);
        }
    }
    return false;
}

Id Graph::createCustomOffset(
    Id owner,
    Id source,
    std::type_index valueType,
    Layout valueLayout,
    std::function<std::any(const std::any&)> project,
    std::function<bool(const std::any&, const std::any&)> equal) {
    auto& original = node(source);
    auto id = createNode(owner, {}, {}, false, 16);
    ++liveIndirectNodes_;
    ++createdIndirectNodes_;
    auto& n = node(id);
    n.kind = NodeKind::offset;
    n.source = source;
    n.type = valueType;
    n.valueLayout = valueLayout;
    n.pendingView = true;
    n.projection = std::make_unique<Projection>(std::move(project));
    n.equal = std::move(equal);
    if (original.seen().has_value()) n.projection->observed = n.projection->project(original.seen());
    rebuildView(id);
    return id;
}
}
