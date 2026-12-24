// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  access.h
//  Created by erhusoft on 2026-12-13.

#pragma once
#include <cstring>
namespace atg {
/// Creates a mutable indirect attribute that initially follows `source`.
template<class T> Attribute<T> Graph::indirect(Id owner, Attribute<T> source) {
    auto& original = node(source.id);
    if (original.type != typeid(T)) throw std::invalid_argument("Invalid source type");
    auto [attribute, part] = placeOf(source.id);
    auto id = createNode(owner, {}, {}, false, 40);
    ++liveIndirectNodes_; ++createdIndirectNodes_;
    auto& n = node(id); n.kind = NodeKind::indirect;
    n.type = typeid(T); n.source = attribute;
    n.valueLayout = Layout::of<T>();
    n.projection = std::make_unique<Projection>([](const std::any& value) { return value; });
    n.projection->initialSource = attribute;
    n.projection->fullRange = !part || part->fullRange;
    n.projection->part = part; n.projection->initialPart = std::move(part);
    n.equal = original.equal; n.pendingView = true;
    rebuildView(id);
    if (traceTable_ && traceTable_->indirectNodeAdded) traceTable_->indirectNodeAdded(id);
    return {id};
}
/// Creates an attribute projecting a typed field at a byte offset.
template<class S, class T>
Attribute<T> Graph::offset(Id owner, Attribute<S> source, std::size_t offset) {
    static_assert(std::is_trivially_copyable_v<S> && std::is_trivially_copyable_v<T>);
    // The caller declares a valid stored field of type T at this byte offset.
    auto& original = node(source.id);
    if (original.type != typeid(S) || offset > sizeof(S) || sizeof(T) > sizeof(S) - offset)
        throw std::invalid_argument("Offset range exceeds source layout");
    if (offset == 0 && sizeof(T) == sizeof(S) && original.kind != NodeKind::direct
        && original.type == typeid(T)) return {source.id};
    auto id = createNode(owner, {}, {}, false, 16);
    ++liveIndirectNodes_; ++createdIndirectNodes_;
    auto& n = node(id); n.kind = NodeKind::offset; n.source = source.id;
    n.type = typeid(T); n.valueLayout = Layout::of<T>(); n.pendingView = true;
    n.projection = std::make_unique<Projection>([offset](const std::any& value) -> std::any {
        const auto& source = std::any_cast<const S&>(value);
        T field;
        std::memcpy(&field, reinterpret_cast<const std::byte*>(&source) + offset, sizeof(T));
        return field;
    });
    n.projection->start = offset;
    n.equal = [](const std::any& a, const std::any& b) {
        return std::any_cast<const T&>(a) == std::any_cast<const T&>(b);
    };
    rebuildView(id); return {id};
}
/// Creates a projected attribute whose equality uses the selected byte range.
template<class T>
Attribute<T> Graph::slice(Id owner, Attribute<T> source, std::size_t offset, std::size_t size) {
    static_assert(std::is_trivially_copyable_v<T>);
    if (offset > sizeof(T) || size > sizeof(T) - offset)
        throw std::invalid_argument("Slice range exceeds source layout");
    node(source.id);
    Attribute<T> result{createNode(owner, {}, {}, false, 16)};
    ++liveIndirectNodes_; ++createdIndirectNodes_;
    auto& n = node(result.id); n.kind = NodeKind::offset; n.source = source.id;
    n.type = typeid(T); n.valueLayout = Layout::of<T>(); n.pendingView = true;
    n.projection = std::make_unique<Projection>([](const std::any& value) { return value; });
    n.projection->fullRange = offset == 0 && size == sizeof(T);
    node(result.id).equal = [offset, size](const std::any& a, const std::any& b) {
        auto first = reinterpret_cast<const std::byte*>(&std::any_cast<const T&>(a));
        auto second = reinterpret_cast<const std::byte*>(&std::any_cast<const T&>(b));
        return std::memcmp(first + offset, second + offset, size) == 0;
    };
    rebuildView(result.id);
    return result;
}
}
