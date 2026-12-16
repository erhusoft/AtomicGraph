// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  id.h
//  Created by erhusoft on 2026-12-13.

#pragma once
#include <atomic>
#include <compare>
#include <cstdint>
#include <stdexcept>
namespace atg {
/// Generational 64-bit handle identifying a node or subgraph inside a ``Graph``.
///
/// Layout: 32-bit slot index (bits 0..31), 16-bit non-reusable graph tag (bits 32..47),
/// and 16-bit slot generation (bits 48..63). Stale handles never alias a later node or graph.
class Id {
    std::uint64_t bits_ = 0;
public:
    /// Creates a null (empty) identity.
    constexpr Id() = default;
    /// Reconstructs an identity from its raw 64-bit representation.
    static constexpr Id fromRaw(std::uint64_t raw) { Id id; id.bits_ = raw; return id; }
    /// Packs a slot index, non-zero graph tag, and non-zero generation into an ``Id``.
    static Id make(std::uint32_t index, std::uint16_t graph, std::uint16_t generation) {
        if (!graph || !generation) throw std::invalid_argument("Invalid identity");
        return fromRaw(std::uint64_t(index) | (std::uint64_t(graph) << 32)
                       | (std::uint64_t(generation) << 48));
    }
    /// Returns the raw 64-bit bit pattern.
    constexpr std::uint64_t raw() const { return bits_; }
    /// Returns the 32-bit slot index.
    constexpr std::uint32_t index() const { return static_cast<std::uint32_t>(bits_); }
    /// Returns the 16-bit graph tag.
    constexpr std::uint16_t graph() const { return static_cast<std::uint16_t>(bits_ >> 32); }
    /// Returns the 16-bit slot generation.
    constexpr std::uint16_t generation() const { return static_cast<std::uint16_t>(bits_ >> 48); }
    /// Returns `true` if this identity is non-null.
    constexpr explicit operator bool() const { return bits_ != 0; }
    constexpr auto operator<=>(const Id&) const = default;
};

/// Allocates the next unique, non-reusable 16-bit graph tag for a newly constructed ``Graph``.
inline std::uint16_t nextGraphTag() {
    static std::atomic<std::uint32_t> next{1};
    const auto tag = next.fetch_add(1, std::memory_order_relaxed);
    if (tag > UINT16_MAX) throw std::overflow_error("Graph tag space exhausted");
    return static_cast<std::uint16_t>(tag);
}
}
