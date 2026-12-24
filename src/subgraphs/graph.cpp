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
    for (auto& each : subgraphs_)
        if (each.object && each.object->hold) each.object->hold->graph_.store(nullptr, std::memory_order_release);
    auto& slot = threadCurrentSubgraph();
    if (slot.graph == this) slot = {};
    // Another graph may have the tag after this one, but not these identities.
    for (std::uint32_t i = 0; i < nodes_.size(); ++i) tag_.hasUsed(nodes_.lastGeneration(i));
    for (const auto& each : subgraphs_)
        tag_.hasUsed(each.object ? each.generation : static_cast<std::uint16_t>(each.generation - 1));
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

std::uint64_t Graph::contextID(Id id) const {
    const auto context = subgraph(id).context;
    if (context == defaultContext_->subgraphContext_) return defaultContext_->contextID_;
    for (const auto& each : sharedContexts_)
        if (const auto shared = each.lock(); shared && shared->subgraphContext_ == context) return shared->contextID_;
    throw std::logic_error("The context of the subgraph has ended");
}

void Graph::drainUpdateCallbacks() {
    if (!needsUpdate_ || insideUpdate()) return;
    suspended_.push_back({});
    struct Guard {
        Graph& graph;
        bool ended = false;
        ~Guard() {
            graph.suspended_.clear();
            // If one of them throws, the ones after it still wait.
            if (!ended) graph.needsUpdate_ = true;
        }
    } guard{*this};
    struct Waiting {
        std::optional<std::uint64_t> orderKey;
        std::weak_ptr<GraphContext> context;
    };
    for (int pass = 0; needsUpdate_ && !invalidated_ && pass < 1024; ++pass) {
        needsUpdate_ = false;
        std::vector<Waiting> all{{defaultContext_->updateCallbackOrderKey_, defaultContext_}};
        std::erase_if(sharedContexts_, [&](const std::weak_ptr<GraphContext>& each) {
            auto context = each.lock();
            if (context) all.push_back({context->updateCallbackOrderKey_, each});
            return !context;
        });
        std::stable_sort(all.begin(), all.end(), [](const auto& a, const auto& b) {
            return a.orderKey && (!b.orderKey || *a.orderKey < *b.orderKey);
        });
        for (auto& each : all) {
            // Those before it may have ended it, or have asked for it.
            auto context = each.context.lock();
            if (invalidated_ || !context || context->invalidated_ || !std::exchange(context->needsUpdate_, false)) continue;
            // It may change its own callback.
            if (auto callback = context->updateCallback_) {
                if (traceTable_ && traceTable_->beginGraphUpdate) traceTable_->beginGraphUpdate();
                callback();
                if (traceTable_ && traceTable_->endGraphUpdate) traceTable_->endGraphUpdate();
            }
        }
    }
    guard.ended = true;
}

bool Graph::hasContextBesides(const GraphContext& context) const {
    auto isOne = [&](const GraphContext& each) { return &each != &context && !each.invalidated_; };
    return isOne(*defaultContext_) || std::any_of(sharedContexts_.begin(), sharedContexts_.end(), [&](const auto& each) {
        auto shared = each.lock();
        return shared && isOne(*shared);
    });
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
        if (ctx.invalidated_ || ctx.toldAtRead_ == externalReadCount_) return;
        ctx.toldAtRead_ = externalReadCount_;
        // It may change its own callback.
        auto callback = ctx.invalidationCallback_;
        if (!callback) return;
        if (traceTable_ && traceTable_->beginGraphInvalidation) traceTable_->beginGraphInvalidation(source);
        // What it reads is not an input of the rule that runs, if any.
        withoutUpdate([&] { callback(source); });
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
    n.owner = owner; n.reservation = reserved; n.valueReservation = valueBlock; n.listSequence = ++listCounter_;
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

bool Graph::hasDependencyBehind(Id id) const {
    for (; contains(id) && node(id).kind != NodeKind::direct; id = node(id).source)
        if (contains(node(id).dependency())) return true;
    return false;
}

bool Graph::hasLiveTerminal(Id id) const { return contains(producerOf(id)); }

ValueState Graph::valueState(Id id) const {
    const auto producer = producerOf(id);
    // A view that follows nothing has only its own.
    auto& n = node(contains(producer) ? producer : id);
    ValueState s = ValueState::none;
    if (n.dirty) s = s | ValueState::dirty;
    if (n.force) s = s | ValueState::pending;
    if (nodes_.timesInStack(n.id.index())) s = s | ValueState::updating;
    if (n.hasValue()) s = s | ValueState::valueExists;
    if (n.mainThreadDirty) s = s | ValueState::mainThread;
    if (n.mainRef) s = s | ValueState::mainRef;
    if (n.requiresMainThread) s = s | ValueState::requiresMainThread;
    if (n.bodyModified) s = s | ValueState::selfModified;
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
    case CounterQueryType::contextNeedsUpdate: return defaultContext_->needsUpdate_ ? 1 : 0;
    case CounterQueryType::needsUpdate: return needsUpdate_ ? 1 : 0;
    case CounterQueryType::mainThreadUpdates: return mainThreadUpdateCount_;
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
    if (!insideUpdate()) throw std::logic_error("No active update");
    if (hasDeadlinePassed()) cancelUpdate();
}

bool Graph::beginTransaction(Id view) {
    // What is read while an update is left aside belongs to it.
    const bool separate = !insideUpdate();
    if (separate) {
        for (auto at = view; contains(at) && node(at).kind != NodeKind::direct; at = node(at).source) {
            const auto dependency = node(at).dependency();
            if (!contains(dependency)) continue;
            drainUpdateCallbacks();
            if (contains(dependency)) prefetchValue(dependency);
            if (!contains(at)) break;
        }
    }
    if (contains(view) && isRuleBacked(view)) beginTransaction();
    return separate;
}

void Graph::prefetchValue(Id id, bool dependenciesUpdated) {
    if (invalidated_) throw std::logic_error("Graph invalidated");
    if (updating_) throw std::logic_error("Use co_await Context::read inside rules");
    auto& n = node(id);
    if (n.kind == NodeKind::direct && !n.evaluate && !n.value.has_value())
        throw std::logic_error("External attribute has no value");
    if (n.dirty || n.pendingView || !n.hasValue()) update(id, dependenciesUpdated);
}

void Graph::prepareExternalRead(Id id) {
    if (invalidated_) throw std::logic_error("Graph invalidated");
    if (updating_) throw std::logic_error("Use co_await Context::read inside rules");
    noteExternalRead();
    const auto& n = node(id);
    bool dependenciesUpdated = false;
    if (n.kind != NodeKind::direct) dependenciesUpdated = beginTransaction(id);
    else if (n.evaluate) beginTransaction();
    prefetchValue(id, dependenciesUpdated);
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
        // Its readers already know if it was out of date, and the updates under way have nothing new to look at.
        if (!wasDirty) propagate(id);
    }
}

// A search sees what an offset is a part of in its place. It goes through an indirect, which has readers of its own.
Id Graph::resolveForSearch(Id id) const {
    while (contains(id) && nodes_.at(id.index()).kind == NodeKind::offset) id = nodes_.at(id.index()).source;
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
        if (node.kind == NodeKind::direct && predicate(candidate)) return true;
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
                // In their order, though the last ones may still be apart from the rest.
                for (const auto source : inputs(candidate)) enqueue(resolveForSearch(source));
            }
        }
        if (options & searchOutputs) {
            // Those that read a part of it are among them.
            for (const auto& slot : node.terminalOutputs) enqueue(slot.reader);
        }
    }
    return false;
}

Id Graph::createCustomOffset(
    Id owner,
    Id source,
    std::type_index valueType,
    Layout valueLayout,
    TakePart take,
    std::function<bool(const std::any&, const std::any&)> equal,
    std::size_t start,
    bool fullRange) {
    node(source);
    auto id = createNode(owner, {}, {}, false, 16);
    ++liveIndirectNodes_;
    ++createdIndirectNodes_;
    auto& n = node(id);
    n.kind = NodeKind::offset;
    n.source = source;
    n.type = valueType;
    n.valueLayout = valueLayout;
    n.pendingView = true;
    n.projection = std::make_unique<Projection>(std::move(take));
    n.projection->start = start;
    n.projection->fullRange = fullRange;
    n.equal = std::move(equal);
    rebuildView(id);
    return id;
}
}
