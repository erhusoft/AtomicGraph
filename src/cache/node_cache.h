// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  node_cache.h
//  Created by erhusoft on 2026-12-13.

#pragma once
#include "identity/id.h"
#include <any>
#include <deque>
#include <functional>
#include <typeindex>
#include <unordered_map>
#include <unordered_set>
#include <vector>
namespace atg {
/// Type-erased cache key combining the rule type, user key type, hash, and equality predicate.
struct CacheKey {
    std::type_index type, keyType;
    std::any value;
    std::size_t hash;
    std::function<bool(const std::any&, const std::any&)> equal;
    /// Builds a typed key with the hash and equality operation of `K`.
    template<class K> static CacheKey make(std::type_index type, K key) {
        auto hash = std::hash<K>{}(key);
        return {type, typeid(K), std::move(key), hash, [](const auto& a, const auto& b) {
            return std::any_cast<const K&>(a) == std::any_cast<const K&>(b);
        }};
    }
    /// Compares the rule type, key type, and stored key value.
    bool operator==(const CacheKey& other) const {
        return type == other.type && keyType == other.keyType && equal(value, other.value);
    }
};
/// Combines the hashes of a cache key and its two type identifiers.
struct CacheKeyHash {
    std::size_t operator()(const CacheKey& key) const {
        return key.hash ^ key.type.hash_code() ^ key.keyType.hash_code();
    }
};
/// Tracks a cached node's age and most recent parking order.
struct CacheEntry { Id node; std::uint8_t age; std::uint64_t parkedAt; };
/// Per-subgraph attribute cache with `O(1)` park/remove and FIFO aging/recycling (`AG::NodeCache`).
class NodeCache {
    std::unordered_map<CacheKey, CacheEntry, CacheKeyHash> entries_;
    std::unordered_map<std::uint64_t, CacheKey> nodeToKey_;
    std::unordered_map<std::type_index, std::deque<std::pair<Id, std::uint64_t>>> parkedByType_;
    std::uint64_t counter_ = 0;
public:
    /// Indicates whether the cache's base zone reservation has been made.
    bool reserved = false;
    /// Tracks rule types with an allocated cache reservation.
    std::unordered_set<std::type_index> reservedTypes;

    /// Finds a cached entry and marks it as active, or returns null if absent.
    CacheEntry* lookup(const CacheKey& key) {
        auto i = entries_.find(key);
        if (i == entries_.end()) return nullptr;
        i->second.age = 0;
        i->second.parkedAt = 0;
        return &i->second;
    }

    /// Stores a node under `key`, optionally adding it to the parked queue.
    void insert(CacheKey key, Id node, bool parked) {
        auto old = entries_.find(key);
        if (old != entries_.end()) nodeToKey_.erase(old->second.node.raw());
        auto parkedAt = parked ? ++counter_ : 0;
        auto [it, inserted] = entries_.insert_or_assign(key, CacheEntry{node,
            static_cast<std::uint8_t>(parked ? 1 : 0), parkedAt});
        (void)inserted;
        nodeToKey_.insert_or_assign(node.raw(), key);
        if (parked) parkedByType_[key.type].emplace_back(node, parkedAt);
    }

    /// Marks an unreferenced cached node as available for later recycling.
    void park(Id node) {
        auto ki = nodeToKey_.find(node.raw());
        if (ki == nodeToKey_.end()) return;
        auto ei = entries_.find(ki->second);
        if (ei == entries_.end() || ei->second.age != 0) return;
        ei->second.age = 1;
        ei->second.parkedAt = ++counter_;
        parkedByType_[ki->second.type].emplace_back(node, ei->second.parkedAt);
    }

    /// Removes a node and its key from the cache.
    void remove(Id node) {
        auto ki = nodeToKey_.find(node.raw());
        if (ki == nodeToKey_.end()) return;
        entries_.erase(ki->second);
        nodeToKey_.erase(ki);
    }

    /// Removes and returns the oldest eligible parked node of `type`.
    Id takeOldest(std::type_index type) {
        auto qi = parkedByType_.find(type);
        if (qi == parkedByType_.end()) return {};
        auto& q = qi->second;
        while (!q.empty()) {
            auto [id, stamp] = q.front();
            auto ki = nodeToKey_.find(id.raw());
            if (ki == nodeToKey_.end()) { q.pop_front(); continue; }
            auto ei = entries_.find(ki->second);
            if (ei == entries_.end() || ei->second.age == 0 || ei->second.parkedAt != stamp) {
                q.pop_front();
                continue;
            }
            if (ei->second.age < 2) {
                // Queue is ordered by parkedAt; all remaining entries were parked later
                // and therefore also have age < 2.
                return {};
            }
            q.pop_front();
            entries_.erase(ei);
            nodeToKey_.erase(ki);
            return id;
        }
        return {};
    }

    /// Ages parked entries and removes nodes reaching `maxAge`.
    std::vector<Id> collect(std::uint8_t maxAge) {
        std::vector<Id> expired;
        for (auto i = entries_.begin(); i != entries_.end();) {
            if (i->second.age && ++i->second.age >= maxAge) {
                auto id = i->second.node;
                expired.push_back(id);
                nodeToKey_.erase(id.raw());
                i = entries_.erase(i);
            } else {
                ++i;
            }
        }
        return expired;
    }
};
}
