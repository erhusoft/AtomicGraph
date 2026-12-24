// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  subgraph.h
//  Created by erhusoft on 2026-12-13.

#pragma once
#include "identity/id.h"
#include "cache/node_cache.h"
#include "pages/zone.h"
#include "tree/tree.h"
#include <atomic>
#include <memory>
#include <optional>
#include <vector>
namespace atg {
/// Token returned by ``Graph::onInvalidate`` that can be passed to ``Graph::removeObserver``.
using ObserverId = std::uint64_t;
class Graph;

/// What those who hold a subgraph share. It outlasts the subgraph, and also its graph, for as long as one of them has it.
class SubgraphHold {
    friend class Graph;
    SubgraphHold(Graph& graph, Id id) : graph_(&graph), id_(id) {}
    std::atomic<std::uint32_t> holders_{1};
    /// None once the subgraph has ended.
    std::atomic<Graph*> graph_;
    const Id id_;
};

/// Lifetime and invalidation container owning attributes, a reservation ``Zone``, and a ``NodeCache``.
struct Subgraph {
    /// Generational identifier of this subgraph.
    Id id;
    /// Invalidation context ID shared by subgraphs in the same ``GraphContext``.
    std::uint32_t context = 1;
    /// `true` once invalidation has started for this subgraph.
    bool falling = false;
    /// Whether the invalidation hook has already been delivered.
    bool invalidationTraced = false;
    /// Whether this subgraph belongs to the active physical removal closure.
    bool removing = false;
    /// Whether it ends because nobody holds it any more.
    bool letGo = false;
    /// `true` once the 24-byte observer vector slot has been reserved in ``zone``
    /// (retained until subgraph invalidation).
    bool hasObserverSlot = false;
    /// Aggregated attribute flag bitmasks for this subgraph and its descendants.
    std::uint8_t summary = 0, dirtyOwn = 0, dirtyDescendant = 0;
    /// User-assigned subgraph index.
    std::uint32_t index = 0;
    /// What those who hold it share, if somebody does.
    SubgraphHold* hold = nullptr;
    /// Page reservation zone owned by this subgraph.
    Zone zone;
    /// Per-subgraph attribute cache keyed by type and user key, made for the first cached attribute.
    std::unique_ptr<NodeCache> cache;
    /// Marks an unreferenced cached attribute as available for recycling.
    void park(Id node) { if (cache) cache->park(node); }
    /// Registered invalidation observers paired with their removable ``ObserverId``.
    std::vector<std::pair<ObserverId, std::function<void()>>> observers;
    /// Attributes owned directly by this subgraph, and parent subgraph links in the DAG.
    std::vector<Id> members, parents;
    /// Child subgraphs paired with their 2-bit edge tags.
    std::vector<std::pair<Id, std::uint8_t>> children;
    /// Root tree element ID (`0` if no tree elements have been recorded in this subgraph).
    TreeElementId treeRoot = 0;
    /// Active stack of open tree elements during tree recording.
    std::vector<TreeElementId> treeStack;
    /// All tree element IDs owned by this subgraph (freed on invalidation).
    std::vector<TreeElementId> treeElements;
    /// Optional attribute that owns this subgraph's tree (`Subgraph(graph:attribute:)`).
    Id treeOwner;
    /// Optional external allocation order for deterministic recording replay.
    std::optional<std::uint64_t> invalidationOrderKey;
};
}
