// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  attribute.h
//  Created by erhusoft on 2026-12-13.

#pragma once
#include "identity/id.h"
#include <cstddef>
#include <cstdint>
#include <optional>
#include <type_traits>
namespace atg {
/// Typed handle to an attribute storing values of type `T` inside a ``Graph``.
///
/// Handles are non-owning value types; lifetime is owned by the attribute's ``Subgraph``.
template<class T> struct Attribute {
    /// Underlying generational node identifier.
    Id id;
    auto operator<=>(const Attribute&) const = default;
};

/// Weak typed reference to an attribute that resolves to `std::nullopt` once its owning
/// subgraph has been invalidated and freed (`WeakAttribute` in SwiftAttributeGraph).
template<class T> struct WeakAttribute {
    /// Underlying node identifier, or null if empty.
    Id id;
    /// Creates an empty weak attribute.
    constexpr WeakAttribute() = default;
    /// Creates a weak reference to `attr`.
    constexpr WeakAttribute(Attribute<T> attr) : id(attr.id) {}
    /// Creates a weak reference from an optional attribute.
    constexpr WeakAttribute(std::optional<Attribute<T>> attr) : id(attr ? attr->id : Id{}) {}
    /// Returns `true` if a non-null identifier is stored (does not check liveness).
    constexpr explicit operator bool() const { return static_cast<bool>(id); }
    constexpr auto operator<=>(const WeakAttribute&) const = default;
};

/// Optional typed handle to an attribute (`OptionalAttribute` in SwiftAttributeGraph).
///
/// Unlike ``WeakAttribute``, reading a non-empty `OptionalAttribute` whose target was freed
/// throws an exception, matching direct ``Attribute`` reads.
template<class T> struct OptionalAttribute {
    /// Wrapped attribute handle, or `std::nullopt` if empty.
    std::optional<Attribute<T>> attribute;
    /// Creates an empty optional attribute.
    constexpr OptionalAttribute() = default;
    /// Wraps `attr`.
    constexpr OptionalAttribute(Attribute<T> attr) : attribute(attr) {}
    /// Wraps an optional attribute.
    constexpr OptionalAttribute(std::optional<Attribute<T>> attr) : attribute(attr) {}
    /// Returns `true` if an attribute handle is present.
    constexpr explicit operator bool() const { return attribute.has_value(); }
    constexpr auto operator<=>(const OptionalAttribute&) const = default;
};

/// State bits of an attribute's value.
enum class ValueState : std::uint8_t {
    /// No state flags set.
    none = 0,
    /// The value may be out of date because a source changed.
    dirty = 1 << 0,
    /// The rule is forced to run on its next update.
    pending = 1 << 1,
    /// The attribute is being brought up to date, or its rule waits for what it reads.
    updating = 1 << 2,
    /// The attribute currently holds a materialized value.
    valueExists = 1 << 3,
    /// The attribute is currently dirty on the main thread (or declared main-thread).
    mainThread = 1 << 4,
    /// The attribute's value may hold a reference created on the main thread.
    mainRef = 1 << 5,
    /// The attribute requires main-thread execution (declared or discovered via `syncMainRef`).
    requiresMainThread = 1 << 6,
    /// The rule has been invalidated by hand, or its body changed, and it has not run since.
    selfModified = 1 << 7,
};
constexpr ValueState operator|(ValueState a, ValueState b) {
    return static_cast<ValueState>(static_cast<std::uint8_t>(a) | static_cast<std::uint8_t>(b));
}
constexpr ValueState operator&(ValueState a, ValueState b) {
    return static_cast<ValueState>(static_cast<std::uint8_t>(a) & static_cast<std::uint8_t>(b));
}
/// Tests whether `bit` is set in `mask`.
constexpr bool hasFlag(ValueState mask, ValueState bit) {
    return (static_cast<std::uint8_t>(mask) & static_cast<std::uint8_t>(bit)) != 0;
}

/// Options controlling attribute value reads.
enum class ValueOptions : std::uint32_t {
    /// Default read behavior (records dependency inside a rule).
    none = 0,
    /// Read without prefetching.
    inputOptionsUnprefetched = 1 << 0,
    /// Synchronize main-thread reference.
    inputOptionsSyncMainRef = 1 << 1,
    /// Mask of the low two input-option bits.
    inputOptionsMask = 0x03,
    /// Suppresses recording a dependency edge when read inside a rule.
    incrementGraphVersion = 1 << 2,
};
constexpr ValueOptions operator|(ValueOptions a, ValueOptions b) {
    return static_cast<ValueOptions>(static_cast<std::uint32_t>(a) | static_cast<std::uint32_t>(b));
}
constexpr ValueOptions operator&(ValueOptions a, ValueOptions b) {
    return static_cast<ValueOptions>(static_cast<std::uint32_t>(a) & static_cast<std::uint32_t>(b));
}
/// Tests whether `bit` is set in `mask`.
constexpr bool hasFlag(ValueOptions mask, ValueOptions bit) {
    return (static_cast<std::uint32_t>(mask) & static_cast<std::uint32_t>(bit)) != 0;
}

/// Flags returned alongside a changed-value read.
enum class ChangedValueFlags : std::uint32_t {
    /// No flags set.
    none = 0,
    /// The value changed since the previous read.
    changed = 1 << 0,
    /// The value requires main-thread access.
    requiresMainThread = 1 << 1,
};
constexpr ChangedValueFlags operator|(ChangedValueFlags a, ChangedValueFlags b) {
    return static_cast<ChangedValueFlags>(static_cast<std::uint32_t>(a) | static_cast<std::uint32_t>(b));
}
constexpr ChangedValueFlags operator&(ChangedValueFlags a, ChangedValueFlags b) {
    return static_cast<ChangedValueFlags>(static_cast<std::uint32_t>(a) & static_cast<std::uint32_t>(b));
}
/// Tests whether `bit` is set in `mask`.
constexpr bool hasFlag(ChangedValueFlags mask, ChangedValueFlags bit) {
    return (static_cast<std::uint32_t>(mask) & static_cast<std::uint32_t>(bit)) != 0;
}

/// Result of a changed-value read, pairing the value with its change status and flags.
template<class T> struct ChangedValue {
    /// The current value of the attribute.
    T value;
    /// `true` if the attribute's value changed since the previous read.
    bool changed = false;
    /// Bitmask of ``ChangedValueFlags`` describing the read.
    ChangedValueFlags flags = ChangedValueFlags::none;
};

/// Logical memory layout used to model body and value reservations inside a ``Zone``.
struct Layout {
    /// Logical byte size.
    std::size_t size = 0;
    /// Power-of-two byte alignment.
    std::uint32_t alignment = 1;
    /// When `true` (or when `size > 128`), the zone reserves an 8-byte boxed pointer slot.
    bool boxed = false;
    /// Whether the value type is plain-old-data (trivially copyable, holding no references).
    bool isPOD = true;
    /// Returns the effective zone reservation layout (boxed pointer if `boxed` or `size > 128`).
    Layout reservation() const { return boxed || size > 128 ? Layout{8, 8} : *this; }
    /// Returns the layout matching `sizeof(T)` and `alignof(T)`.
    template<class T> static constexpr Layout of() {
        return {sizeof(T), alignof(T), false, std::is_trivially_copyable_v<T>};
    }
};
}
