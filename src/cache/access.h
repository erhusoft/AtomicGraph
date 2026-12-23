// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  access.h
//  Created by erhusoft on 2026-12-13.

#pragma once
namespace atg {
/// Returns a cached attribute when its key still names a live node.
template<class T, class K>
std::optional<Attribute<T>> Graph::cachedIfExists(Id owner, K key, std::type_index type) {
    if (!owner) owner = evaluating_ ? node(evaluating_).owner : root_;
    if (!isValid(owner)) throw std::invalid_argument("Invalid cache owner");
    auto& cache = subgraph(owner).cache;
    if (!cache) return {};
    auto entry = cache->lookup(CacheKey::make(type, std::move(key)));
    if (!entry || !contains(entry->node)) return {};
    auto id = entry->node;
    if (!evaluating_ && node(id).outputs.empty()) cache->park(id);
    return Attribute<T>{id};
}
/// Returns a cached attribute or creates one, recycling an eligible parked node.
template<class T, class K, class F>
Attribute<T> Graph::cached(Id owner, K key, F factory, std::type_index type) {
    if (!owner) owner = evaluating_ ? node(evaluating_).owner : root_;
    if (auto existing = cachedIfExists<T>(owner, key, type)) return *existing;
    auto& sg = subgraph(owner);
    if (!sg.cache) sg.cache = std::make_unique<NodeCache>();
    auto& cache = *sg.cache;
    if (!cache.reserved) { sg.zone.allocate(280, 8); cache.reserved = true; }
    if (cache.reservedTypes.insert(type).second) sg.zone.allocate(40, 8);
    auto reuse = cache.takeOldest(type);
    if (reuse) { removeAllInputs(reuse); recycling_ = reuse; }
    struct Reset { Id& id; ~Reset() { id = {}; } } reset{recycling_};
    auto made = factory(owner);
    if (node(made.id).owner != owner || node(made.id).type != typeid(T))
        throw std::logic_error("Cache factory returned invalid node");
    cache.insert(CacheKey::make(type, std::move(key)), made.id,
                 !evaluating_ && node(made.id).outputs.empty());
    return made;
}
}
