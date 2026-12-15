// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  any_attribute.h
//  Created by erhusoft on 2026-12-13.

#pragma once
#include "attributes/attribute.h"
#include <any>
#include <cstddef>
#include <cstring>
#include <functional>
#include <optional>
#include <type_traits>
namespace atg {
/// Type-erased handle to any attribute in a ``Graph`` (`AnyAttribute` in SwiftAttributeGraph).
struct AnyAttribute {
    /// Underlying generational node identifier.
    Id id;
    /// Creates a null type-erased attribute.
    constexpr AnyAttribute() = default;
    /// Creates a type-erased attribute from a raw ``Id``.
    constexpr explicit AnyAttribute(Id raw) : id(raw) {}
    /// Erases the value type of a typed ``Attribute<T>``.
    template<class T> constexpr AnyAttribute(Attribute<T> attr) : id(attr.id) {}
    /// Casts back to a typed ``Attribute<T>`` (caller must ensure matching stored type).
    template<class T> constexpr Attribute<T> typed() const { return Attribute<T>{id}; }
    /// Returns `true` if the identifier is non-null.
    constexpr explicit operator bool() const { return static_cast<bool>(id); }
    constexpr auto operator<=>(const AnyAttribute&) const = default;
};

/// Type-erased weak reference to an attribute (`AnyWeakAttribute` in SwiftAttributeGraph).
struct AnyWeakAttribute {
    /// Underlying node identifier, or null if empty.
    Id id;
    /// Creates an empty weak type-erased attribute.
    constexpr AnyWeakAttribute() = default;
    /// Creates a weak reference from an ``AnyAttribute``.
    constexpr AnyWeakAttribute(AnyAttribute attr) : id(attr.id) {}
    /// Erases a typed ``WeakAttribute<T>``.
    template<class T> constexpr AnyWeakAttribute(WeakAttribute<T> weak) : id(weak.id) {}
    /// Returns `true` if a non-null identifier is stored.
    constexpr explicit operator bool() const { return static_cast<bool>(id); }
    constexpr auto operator<=>(const AnyWeakAttribute&) const = default;
};

/// Type-erased optional reference to an attribute (`AnyOptionalAttribute` in SwiftAttributeGraph).
struct AnyOptionalAttribute {
    /// Wrapped type-erased attribute, or `std::nullopt` if empty.
    std::optional<AnyAttribute> attribute;
    /// Creates an empty optional type-erased attribute.
    constexpr AnyOptionalAttribute() = default;
    /// Wraps `attr`.
    constexpr AnyOptionalAttribute(AnyAttribute attr) : attribute(attr) {}
    /// Erases a typed ``OptionalAttribute<T>``.
    template<class T> constexpr AnyOptionalAttribute(OptionalAttribute<T> opt)
        : attribute(opt.attribute ? std::optional<AnyAttribute>(AnyAttribute{opt.attribute->id}) : std::nullopt) {}
    /// Returns `true` if an attribute handle is present.
    constexpr explicit operator bool() const { return attribute.has_value(); }
    constexpr auto operator<=>(const AnyOptionalAttribute&) const = default;
};

/// Typed byte offset from a trivially copyable struct `S` to a field of type `T` (`PointerOffset`).
template<class S, class T>
struct PointerOffset {
    static_assert(std::is_trivially_copyable_v<S> && std::is_trivially_copyable_v<T>);
    /// Byte offset from the start of `S`.
    std::size_t bytes = 0;
    /// Creates a typed offset from a raw byte offset.
    constexpr explicit PointerOffset(std::size_t byteOffset) : bytes(byteOffset) {}
    constexpr auto operator<=>(const PointerOffset&) const = default;
};

/// Value comparison policy controlling equality cut for an attribute (`ComparisonMode`).
enum class ComparisonMode {
    /// Compare using `T::operator==`.
    equatableAlways,
    /// Use bitwise `memcmp` for trivially copyable types, falling back to `operator==`.
    equatableUnlessPOD,
    /// Always compare raw object bytes via `memcmp` (requires trivially copyable `T`).
    bitwise,
};

/// Builds a type-erased equality predicate for `T` according to `mode`.
template<class T>
std::function<bool(const std::any&, const std::any&)> makeComparator(ComparisonMode mode) {
    if (mode == ComparisonMode::bitwise) {
        if constexpr (std::is_trivially_copyable_v<T>) {
            return [](const std::any& a, const std::any& b) {
                const auto& lhs = std::any_cast<const T&>(a);
                const auto& rhs = std::any_cast<const T&>(b);
                return std::memcmp(&lhs, &rhs, sizeof(T)) == 0;
            };
        } else {
            throw std::invalid_argument("ComparisonMode::bitwise requires trivially copyable type");
        }
    }
    if (mode == ComparisonMode::equatableUnlessPOD) {
        if constexpr (std::is_trivially_copyable_v<T>) {
            return [](const std::any& a, const std::any& b) {
                const auto& lhs = std::any_cast<const T&>(a);
                const auto& rhs = std::any_cast<const T&>(b);
                return std::memcmp(&lhs, &rhs, sizeof(T)) == 0;
            };
        }
    }
    return [](const std::any& a, const std::any& b) {
        return std::any_cast<const T&>(a) == std::any_cast<const T&>(b);
    };
}
}
