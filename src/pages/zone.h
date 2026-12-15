// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  zone.h
//  Created by erhusoft on 2026-12-13.

#pragma once
#include "pages/pool.h"
#include <algorithm>
#include <array>
#include <cstddef>
#include <optional>
#include <unordered_map>
#include <vector>
namespace atg {
/// Reserved byte range inside a 512-byte ``Zone`` page.
struct Block {
    /// Global page number assigned by ``PagePool``.
    std::uint32_t page = 0;
    /// Byte offset within the page.
    std::size_t start = 0;
    /// Reserved byte length.
    std::size_t size = 0;
    /// Sequential local page index within the owning subgraph.
    std::uint32_t local = 0;
    /// Returns the linear byte offset (`page * 512 + start`).
    std::uint64_t offset() const { return std::uint64_t(page) * 512 + start; }
};

/// Subgraph-owned page reservation allocator modeling `AG::data::zone`.
///
/// Uses 512-byte pages with 24-byte headers, side-page reservations for blocks `>= 257` bytes,
/// and `O(1)` bucketed exact-size recycling.
class Zone {
    static constexpr std::size_t kSmallBucketMax = 64;
    std::vector<std::uint32_t> owned_;
    std::array<std::vector<Block>, kSmallBucketMax + 1> smallFree_;
    std::unordered_map<std::size_t, std::vector<Block>> largeFree_;
    std::uint32_t current_ = 0, local_ = 0;
    std::size_t used_ = 0;
    /// Rounds a byte offset up to a valid power-of-two alignment.
    static std::size_t aligned(std::size_t size, std::size_t align) {
        if (!align || (align & (align - 1))) throw std::invalid_argument("Invalid alignment");
        if (size > UINT32_MAX - align) throw std::overflow_error("Reservation too large");
        return (size + align - 1) & ~(align - 1);
    }
    /// Obtains a page from the shared pool and records zone ownership.
    std::uint32_t take() {
        auto page = PagePool::shared().take();
        owned_.push_back(page); return page;
    }
    /// Removes a compatible freed block from a size bucket.
    static std::optional<Block> takeFrom(std::vector<Block>& bucket, std::size_t align) {
        for (auto i = bucket.size(); i > 0; --i) {
            auto b = bucket[i - 1];
            if (b.start % align == 0) {
                bucket.erase(bucket.begin() + static_cast<std::ptrdiff_t>(i - 1));
                return b;
            }
        }
        return {};
    }
    /// Finds a reusable block of the requested size and alignment.
    std::optional<Block> recycle(std::size_t size, std::size_t align) {
        if (size <= kSmallBucketMax) return takeFrom(smallFree_[size], align);
        auto it = largeFree_.find(size);
        if (it == largeFree_.end()) return {};
        return takeFrom(it->second, align);
    }
public:
    Zone() = default;
    Zone(const Zone&) = delete;
    Zone& operator=(const Zone&) = delete;
    ~Zone() { release(); }
    /// Releases all owned pages back to ``PagePool`` and resets zone state.
    void release() {
        for (auto p : owned_) PagePool::shared().give(p);
        owned_.clear();
        for (auto& b : smallFree_) b.clear();
        largeFree_.clear();
        current_ = 0; local_ = 0; used_ = 0;
    }
    /// Returns the number of pages currently owned by this zone.
    std::size_t pageCount() const { return owned_.size(); }
    /// Returns a freed block to the zone's free buckets (rounded to 4-byte alignment, min 8 bytes).
    void give(Block block) {
        auto start = aligned(block.start, 4);
        if (start - block.start > block.size) return;
        block.size -= start - block.start; block.start = start;
        if (block.size < 8) return;
        if (block.size <= kSmallBucketMax) smallFree_[block.size].push_back(block);
        else largeFree_[block.size].push_back(block);
    }
    /// Reserves `size` bytes with `align` alignment, recycling exact-size blocks when eligible.
    Block allocate(std::size_t size, std::size_t align, bool edge = false) {
        auto start = aligned(used_, align);
        if (size > UINT32_MAX - 512) throw std::invalid_argument("Invalid size");
        if (size <= 16 || edge) if (auto b = recycle(size, align)) return *b;
        if (!current_ || start + size > 512) {
            if (current_ && used_ < 512) give({current_, used_, 512 - used_});
            if (current_) used_ = 512;
            start = aligned(24, align);
            if (size >= 257) {
                auto count = (start + size + 511) / 512;
                auto page = take();
                for (std::size_t i = 1; i < count; ++i) take();
                if (!current_) { current_ = page; used_ = count == 1 ? start + size : 512; }
                return {page, start, size, local_};
            }
            if (current_) ++local_;
            current_ = take();
        }
        used_ = start + size;
        return {current_, start, size, local_};
    }
    /// Grows an edge block in place when possible, or relocates it and returns the old block.
    void reallocate(Block& block, std::size_t size, std::size_t align) {
        if (size < block.size) throw std::invalid_argument("Cannot shrink edge reservation");
        if (block.size && block.page == current_ && block.start + block.size == used_
            && block.start + size <= 512) {
            used_ = block.start + size; block.size = size; return;
        }
        auto replacement = allocate(size, align, true);
        if (block.size) give(block);
        block = replacement;
    }
};
}
