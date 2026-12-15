// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  scope.h
//  Created by erhusoft on 2026-12-13.

#pragma once
#include "identity/id.h"
#include <utility>
namespace atg {
class Graph;

/// Thread-local binding tracking the active subgraph for implicit attribute creation.
struct CurrentSubgraphSlot {
    Graph* graph = nullptr;
    Id id;
};

/// Returns the thread-local ``CurrentSubgraphSlot``.
inline CurrentSubgraphSlot& threadCurrentSubgraph() {
    thread_local CurrentSubgraphSlot slot;
    return slot;
}

/// Move-only RAII owner of a subgraph (`SubgraphLease` in SwiftAttributeGraph).
///
/// Destroying the lease automatically invalidates its subgraph (if still live and non-root),
/// notifying observers and freeing owned attributes.
class SubgraphLease {
    Graph* graph_ = nullptr;
    Id id_;
public:
    /// Creates an empty lease owning no subgraph.
    SubgraphLease() = default;
    /// Creates a new subgraph under `parent` (or the graph root) and takes ownership of it.
    explicit SubgraphLease(Graph& graph, Id parent = {});
    /// Takes ownership of an already-created subgraph `existing`.
    static SubgraphLease adopt(Graph& graph, Id existing) {
        SubgraphLease lease;
        lease.graph_ = &graph;
        lease.id_ = existing;
        return lease;
    }
    SubgraphLease(const SubgraphLease&) = delete;
    SubgraphLease& operator=(const SubgraphLease&) = delete;
    /// Transfers subgraph ownership from another lease.
    SubgraphLease(SubgraphLease&& other) noexcept
        : graph_(std::exchange(other.graph_, nullptr)), id_(std::exchange(other.id_, {})) {}
    /// Replaces this lease with ownership transferred from another lease.
    SubgraphLease& operator=(SubgraphLease&& other) noexcept;
    /// Invalidates the owned subgraph when the lease goes out of scope.
    ~SubgraphLease();

    /// Returns the owned subgraph's identifier.
    Id id() const { return id_; }
    /// Returns `true` if this lease currently owns a subgraph.
    explicit operator bool() const { return graph_ != nullptr && static_cast<bool>(id_); }
    /// Detaches and returns the subgraph identifier without invalidating it.
    Id release() {
        graph_ = nullptr;
        return std::exchange(id_, {});
    }
};
}
