// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  context.cpp
//  Created by erhusoft on 2026-12-13.

#include "subgraphs/context.h"
#include "subgraphs/graph.h"
#include <stdexcept>
namespace atg {
GraphContext::~GraphContext() {
    if (!invalidated_ && graph_ && !graph_->isInvalidated() && subgraphContext_ != 1) {
        invalidate();
    }
}

void GraphContext::setUpdateCallback(std::function<void()> callback) {
    if (invalidated_ || !graph_ || graph_->isInvalidated())
        throw std::logic_error("GraphContext invalidated");
    updateCallback_ = std::move(callback);
}

void GraphContext::setInvalidationCallback(std::function<void(Id)> callback) {
    if (invalidated_ || !graph_ || graph_->isInvalidated())
        throw std::logic_error("GraphContext invalidated");
    invalidationCallback_ = std::move(callback);
}

void GraphContext::setNeedsUpdate() {
    if (invalidated_ || !graph_ || graph_->isInvalidated())
        throw std::logic_error("GraphContext invalidated");
    bool wasNeeded = needsUpdate_;
    needsUpdate_ = true;
    graph_->markNeedsUpdateFromContext(!wasNeeded);
}

Id GraphContext::makeSubgraph(Id parent) {
    if (invalidated_ || !graph_ || graph_->isInvalidated())
        throw std::logic_error("GraphContext invalidated");
    return graph_->makeSubgraph(parent, subgraphContext_);
}

std::uint64_t GraphContext::counter(CounterQueryType query) const {
    if (invalidated_ || !graph_ || graph_->isInvalidated())
        throw std::logic_error("GraphContext invalidated");
    switch (query) {
    case CounterQueryType::contextID: return contextID_;
    case CounterQueryType::graphID: return graphID_;
    case CounterQueryType::contextNeedsUpdate: return needsUpdate_ ? 1 : 0;
    case CounterQueryType::contextThreadUpdating:
        return graph_->isContextUpdating(subgraphContext_) ? 1 : 0;
    default:
        return graph_->counter(query);
    }
}

void GraphContext::invalidate() {
    if (invalidated_) return;
    invalidated_ = true;
    if (!graph_ || graph_->isInvalidated()) return;
    if (graph_->hasContextBesides(*this) || graph_->isUpdating()) graph_->invalidateContext(subgraphContext_);
    else graph_->invalidate();
}
}
