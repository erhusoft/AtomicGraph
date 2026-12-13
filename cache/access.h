#pragma once
namespace atg {
template<class T, class K>
std::optional<Attribute<T>> Graph::cachedIfExists(Id owner, K key, std::type_index type) {
    if (!owner) owner = evaluating_ ? node(evaluating_).owner : root_;
    if (!isValid(owner)) throw std::invalid_argument("Invalid cache owner");
    auto& cache = subgraph(owner).cache;
    auto entry = cache.lookup(CacheKey::make(type, std::move(key)));
    if (!entry || !contains(entry->node)) return {};
    auto id = entry->node;
    if (!evaluating_ && node(id).outputs.empty()) cache.park(id);
    return Attribute<T>{id};
}
template<class T, class K, class F>
Attribute<T> Graph::cached(Id owner, K key, F factory, std::type_index type) {
    if (!owner) owner = evaluating_ ? node(evaluating_).owner : root_;
    if (auto existing = cachedIfExists<T>(owner, key, type)) return *existing;
    auto& sg = subgraph(owner); auto& cache = sg.cache;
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
