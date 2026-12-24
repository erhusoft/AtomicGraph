// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  node_table.h
//  Created by erhusoft on 2026-12-13.

#pragma once
#include "attributes/node.h"
#include <array>
#include <cstddef>
#include <cstdint>
#include <memory>
#include <vector>
namespace atg {
/// Chunked slab and parallel SoA metadata table storing all ``Node`` slots of a ``Graph``.
///
/// Nodes are allocated in fixed-size chunks of 256 so ``Node&`` references stay stable across
/// allocations while hot metadata (`generations`, `live`, `inStack`, `visitEpoch`) lives in
/// contiguous flat arrays for `O(1)` lookup, cycle detection, and zero-allocation propagation.
class NodeTable {
    static constexpr std::size_t kChunkShift = 8;
    static constexpr std::size_t kChunkSize = std::size_t{1} << kChunkShift;
    static constexpr std::size_t kChunkMask = kChunkSize - 1;

    std::vector<std::unique_ptr<std::array<Node, kChunkSize>>> chunks_;
    std::vector<std::uint16_t> generations_;
    std::vector<std::uint8_t> live_;
    std::vector<std::uint8_t> timesInStack_;
    std::vector<std::uint32_t> visitEpoch_;
    std::vector<std::uint32_t> freeList_;
    std::uint32_t currentEpoch_ = 0;
    std::uint16_t firstGeneration_;

public:
    /// - Parameter firstGeneration: The one that each new slot begins with.
    explicit NodeTable(std::uint16_t firstGeneration = 1) : firstGeneration_(firstGeneration) {}
    /// Total number of slots allocated (live or freed).
    std::size_t size() const { return generations_.size(); }

    /// Returns `true` if `id` refers to a live slot belonging to `graphTag` with matching generation.
    bool contains(Id id, std::uint16_t graphTag) const {
        if (!id || id.graph() != graphTag) return false;
        auto idx = id.index();
        return idx < generations_.size() && live_[idx] && generations_[idx] == id.generation();
    }

    /// Returns `true` if slot `idx` is currently live.
    bool isLiveIndex(std::uint32_t idx) const {
        return idx < live_.size() && live_[idx] != 0;
    }

    /// Returns a mutable reference to the ``Node`` at slot `idx`.
    Node& at(std::uint32_t idx) {
        return (*chunks_[idx >> kChunkShift])[idx & kChunkMask];
    }

    /// Returns a const reference to the ``Node`` at slot `idx`.
    const Node& at(std::uint32_t idx) const {
        return (*chunks_[idx >> kChunkShift])[idx & kChunkMask];
    }

    /// Allocates or reuses a slot and returns its new ``Id`` and reset ``Node`` reference.
    std::pair<Id, Node&> allocate(std::uint16_t graphTag) {
        std::uint32_t idx;
        if (freeList_.empty()) {
            idx = static_cast<std::uint32_t>(generations_.size());
            if ((idx & kChunkMask) == 0) {
                chunks_.push_back(std::make_unique<std::array<Node, kChunkSize>>());
            }
            generations_.push_back(firstGeneration_);
            live_.push_back(1);
            timesInStack_.push_back(0);
            visitEpoch_.push_back(0);
        } else {
            idx = freeList_.back();
            freeList_.pop_back();
            live_[idx] = 1;
            timesInStack_[idx] = 0;
        }
        auto id = Id::make(idx, graphTag, generations_[idx]);
        auto& n = at(idx);
        n = Node{};
        n.id = id;
        return {id, n};
    }

    /// Frees slot `idx`, advancing its generation or retiring the slot if exhausted.
    void free(std::uint32_t idx) {
        live_[idx] = 0;
        timesInStack_[idx] = 0;
        at(idx) = Node{};
        if (generations_[idx] != UINT16_MAX) {
            ++generations_[idx];
            freeList_.push_back(idx);
        } else {
            generations_[idx] = 0;
        }
    }

    /// The last generation that slot `idx` has used. A free one is already in the next, or in zero if it has none left.
    std::uint16_t lastGeneration(std::uint32_t idx) const {
        return live_[idx] ? generations_[idx] : static_cast<std::uint16_t>(generations_[idx] - 1);
    }

    /// Returns how many times slot `idx` is on the stacks of the updates under way: more than once only in a cycle.
    unsigned timesInStack(std::uint32_t idx) const { return timesInStack_[idx]; }
    /// Notes that slot `idx` has been put on a stack.
    void enterStack(std::uint32_t idx) { ++timesInStack_[idx]; }
    /// Notes that slot `idx` has been taken from a stack.
    void leaveStack(std::uint32_t idx) { if (timesInStack_[idx]) --timesInStack_[idx]; }

    /// Advances and returns a fresh visitation epoch for zero-allocation graph traversals.
    std::uint32_t nextVisitEpoch() {
        if (++currentEpoch_ == 0) {
            std::fill(visitEpoch_.begin(), visitEpoch_.end(), 0);
            currentEpoch_ = 1;
        }
        return currentEpoch_;
    }

    /// Marks slot `idx` visited in `epoch`; returns `false` if already visited in this epoch.
    bool markVisited(std::uint32_t idx, std::uint32_t epoch) {
        if (visitEpoch_[idx] == epoch) return false;
        visitEpoch_[idx] = epoch;
        return true;
    }
    /// Whether slot `idx` was last visited in `epoch`.
    bool isVisited(std::uint32_t idx, std::uint32_t epoch) const { return visitEpoch_[idx] == epoch; }
};
}
