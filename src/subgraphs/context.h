// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  context.h
//  Created by erhusoft on 2026-12-13.

#pragma once
#include "identity/id.h"
#include <cstdint>
#include <functional>
#include <memory>
#include <optional>
namespace atg {
class Graph;
enum class CounterQueryType;

/// Update-callback and invalidation-scoping context associated with a ``Graph``.
///
/// A graph has a default context (`Graph::defaultContext()`) and any number of shared contexts
/// (`Graph::makeSharedContext()`). All contexts share the graph's attributes and `graphID`, while
/// maintaining independent `contextID`, `subgraphContext`, `userContext`, update/invalidation
/// callbacks, and `needsUpdate` flags.
class GraphContext : public std::enable_shared_from_this<GraphContext> {
    friend class Graph;
    Graph* graph_ = nullptr;
    std::uint64_t contextID_ = 0;
    std::uint64_t graphID_ = 0;
    std::uint32_t subgraphContext_ = 1;
    void* userContext_ = nullptr;
    std::function<void()> updateCallback_;
    std::optional<std::uint64_t> updateCallbackOrderKey_;
    std::function<void(Id)> invalidationCallback_;
    /// How many reads from outside there had been when it was last told of a change.
    std::uint64_t toldAtRead_ = 0;
    bool needsUpdate_ = false;
    bool invalidated_ = false;

    GraphContext(Graph& graph, std::uint64_t contextID, std::uint64_t graphID, std::uint32_t subgraphContext)
        : graph_(&graph), contextID_(contextID), graphID_(graphID), subgraphContext_(subgraphContext) {}

public:
    /// Releases this context and its callback registrations.
    ~GraphContext();
    GraphContext(const GraphContext&) = delete;
    GraphContext& operator=(const GraphContext&) = delete;

    /// Process-wide unique identifier of this context (`CounterQueryType::contextID`).
    std::uint64_t contextID() const { return contextID_; }
    /// Process-wide identifier of the owning graph (`CounterQueryType::graphID`).
    std::uint64_t graphID() const { return graphID_; }
    /// Invalidation scope ID assigned to subgraphs created through this context.
    std::uint32_t subgraphContext() const { return subgraphContext_; }
    /// Returns the opaque user context pointer.
    void* userContext() const { return userContext_; }
    /// Sets the opaque user context pointer.
    void setUserContext(void* ptr) { userContext_ = ptr; }
    /// Returns `true` if this context has been invalidated.
    bool isInvalidated() const { return invalidated_; }
    /// Returns `true` if this context currently has a pending update notification.
    bool needsUpdate() const { return needsUpdate_; }

    /// Registers a callback invoked when pending updates are drained for this context.
    void setUpdateCallback(std::function<void()> callback);
    /// Orders replay callbacks by recorded context order. Contexts without a key keep creation order.
    void setUpdateCallbackOrderKey(std::uint64_t key) { updateCallbackOrderKey_ = key; }
    /// Removes a previously recorded callback order key.
    void clearUpdateCallbackOrderKey() { updateCallbackOrderKey_.reset(); }
    /// Registers a callback invoked during dirty propagation when an attribute of another context dirties a clean
    /// consumer of this one that some rule reads.
    ///
    /// It is told the first time only, until something is read from outside of any update: there is nothing new for it
    /// before that. What it reads is not an input of the rule that runs, if any.
    void setInvalidationCallback(std::function<void(Id)> callback);
    /// Marks this context and its owning graph as needing an update.
    void setNeedsUpdate();
    /// Creates a new subgraph scoped to this context's invalidation domain.
    Id makeSubgraph(Id parent = {});
    /// Queries a graph or per-context counter.
    std::uint64_t counter(CounterQueryType query) const;
    /// Invalidates all live subgraphs belonging to this context without affecting other contexts. With the last one goes
    /// the whole graph.
    void invalidate();
};
}
