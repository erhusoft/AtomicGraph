//  AtomicGraph
//  graph.cpp
//  Created by erhusoft on 2026-12-13.

#include "subgraphs/graph.h"
#include <algorithm>
#include <unordered_set>
namespace atg {
namespace {
std::uint64_t nextGlobalCounterId() {
    static std::uint64_t next = 1;
    return next++;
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

void Graph::drainUpdateCallbacks() {
    if (updating_ || inUpdateCallback_) return;
    inUpdateCallback_ = true;
    struct Guard { bool& flag; ~Guard() { flag = false; } } guard{inUpdateCallback_};
    for (int iter = 0; iter < 1024; ++iter) {
        std::vector<std::function<void()>> toRun;
        bool firedAny = false;
        if (defaultContext_ && defaultContext_->needsUpdate_) {
            defaultContext_->needsUpdate_ = false;
            defaultContext_->counterNeedsUpdate_ = false;
            firedAny = true;
            if (defaultContext_->updateCallback_) toRun.push_back(defaultContext_->updateCallback_);
        }
        std::erase_if(sharedContexts_, [&](const std::weak_ptr<GraphContext>& w) {
            auto ctx = w.lock();
            if (!ctx) return true;
            if (!ctx->invalidated_ && ctx->needsUpdate_) {
                ctx->needsUpdate_ = false;
                ctx->counterNeedsUpdate_ = false;
                firedAny = true;
                if (ctx->updateCallback_) toRun.push_back(ctx->updateCallback_);
            }
            return false;
        });
        if (!firedAny) break;
        needsUpdate_ = false;
        for (auto& cb : toRun) cb();
    }
}

void Graph::clearContextNeedsUpdate() {
    if (defaultContext_) defaultContext_->counterNeedsUpdate_ = false;
    for (auto& w : sharedContexts_) if (auto ctx = w.lock()) ctx->counterNeedsUpdate_ = false;
}

bool Graph::isContextUpdating(std::uint32_t sgContext) const {
    if (!updating_ || !evaluating_ || !contains(evaluating_)) return false;
    auto ownerId = node(evaluating_).owner;
    return isLive(ownerId) && subgraph(ownerId).context == sgContext;
}

void Graph::invalidateContext(std::uint32_t sgContext) {
    if (invalidated_) return;
    std::vector<Id> targets;
    for (auto& slot : subgraphs_) {
        if (slot.object && slot.object->id != root_ && slot.object->context == sgContext && !slot.object->falling)
            targets.push_back(slot.object->id);
    }
    // Defer subgraph invalidation across the batch to match AG::Graph::Context::~Context (0x1b1a53084).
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

void Graph::notifyCrossContextInvalidation(Id consumer, std::uint32_t sourceContext) {
    if (!contains(consumer)) return;
    auto targetContext = subgraph(node(consumer).owner).context;
    if (targetContext == sourceContext) return;
    if (defaultContext_ && defaultContext_->subgraphContext_ == targetContext) {
        if (!defaultContext_->invalidated_ && defaultContext_->invalidationCallback_)
            defaultContext_->invalidationCallback_(consumer);
        return;
    }
    for (auto& w : sharedContexts_) {
        if (auto ctx = w.lock()) {
            if (ctx->subgraphContext_ == targetContext && !ctx->invalidated_ && ctx->invalidationCallback_) {
                ctx->invalidationCallback_(consumer);
                return;
            }
        }
    }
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
Node& Graph::node(Id id) {
    if (!contains(id)) throw std::invalid_argument("Dead or foreign attribute");
    return nodes_.at(id.index());
}
const Node& Graph::node(Id id) const { return const_cast<Graph*>(this)->node(id); }
Subgraph& Graph::subgraph(Id id) {
    if (!isLive(id)) throw std::invalid_argument("Dead or foreign subgraph");
    return *subgraphs_[id.index()].object;
}
const Subgraph& Graph::subgraph(Id id) const { return const_cast<Graph*>(this)->subgraph(id); }
bool Graph::contains(Id id) const {
    return nodes_.contains(id, tag_);
}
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
    p.children.emplace_back(child, tag & 3); c.parents.push_back(parent);
    if (!traces_.empty()) emitTrace(TraceEventKind::addChild, parent, child);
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
}
std::vector<std::pair<Id, std::uint8_t>> Graph::children(Id id) const {
    return subgraph(id).children;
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
        n.body.reset(); n.evaluate = {}; n.force = true; n.dirty = true; n.reused = true;
        return id;
    }
    body = body.reservation(); value = value.reservation();
    auto mask = body.alignment - 1;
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
    case CounterQueryType::contextThreadUpdating: return updating_ ? 1 : 0;
    case CounterQueryType::threadUpdating: return updating_ ? 1 : 0;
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

ObserverId Graph::onValueChanged(Id id, std::function<void()> callback) {
    auto& n = node(id);
    auto obsId = nextObserverId_++;
    n.valueObservers.emplace_back(obsId, std::move(callback));
    return obsId;
}

void Graph::removeValueObserver(Id id, ObserverId observerId) {
    if (!contains(id)) return;
    auto& obs = node(id).valueObservers;
    std::erase_if(obs, [&](const auto& entry) { return entry.first == observerId; });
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

void Graph::validate(Id id) const {
    if (invalidated_) throw std::logic_error("Graph invalidated");
    if (!contains(id)) throw std::logic_error("Invalid or dead attribute");
    const auto& n = node(id);
    if (!isLive(n.owner)) throw std::logic_error("Attribute owner subgraph is dead");
}

void Graph::mutateBody(Id id, const std::function<void(std::any&)>& mutator, bool invalidating) {
    if (invalidated_) throw std::logic_error("Graph invalidated");
    auto& n = node(id);
    mutator(n.body);
    if (!traces_.empty()) emitTrace(TraceEventKind::mutateBody, id);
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
    n.project = std::move(project);
    n.equal = std::move(equal);
    const auto& srcVal = original.kind == NodeKind::direct ? original.value : original.observed;
    if (srcVal.has_value()) n.observed = n.project(srcVal);
    rebuildView(id);
    return id;
}
}
