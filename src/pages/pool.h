// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  pool.h
//  Created by erhusoft on 2026-12-13.

#pragma once
#include <bit>
#include <cstdint>
#include <mutex>
#include <stdexcept>
#include <vector>
namespace atg {
/// Page numbers kept in a bitmap of 64-page words, searched from a cursor word.
///
/// A new page comes from a circular search over the words that starts at the cursor. Each word with room
/// moves the cursor to it, and the search goes on from there until it has made as many steps as there are
/// words; the page taken is the lowest free one of the last word found. The map only grows, at its end,
/// when it has no room left. Returning a page leaves the cursor where it is.
class PageBitmap {
    std::vector<std::uint64_t> words_;
    std::uint32_t used_ = 0, cursor_ = 0;
public:
    /// Reserves a page and returns its number, counted from 1.
    std::uint32_t take() {
        const auto count = static_cast<std::uint32_t>(words_.size());
        std::uint64_t index = std::uint64_t(count) * 64;
        if (used_ + 1 <= std::uint64_t(count) * 64) {
            for (std::uint32_t step = 0; step < count; ++step) {
                auto word = cursor_ + step;
                if (word >= count) word -= count;
                if (words_[word] == ~std::uint64_t(0)) continue;
                index = std::uint64_t(word) * 64 + std::countr_zero(~words_[word]);
                cursor_ = word;
            }
        }
        if (index / 64 == words_.size()) {
            if (index / 64 >= UINT32_MAX / 512 / 64) throw std::overflow_error("Page space exhausted");
            words_.push_back(0);
        }
        words_[index / 64] |= std::uint64_t(1) << (index % 64);
        ++used_;
        return static_cast<std::uint32_t>(index + 1);
    }
    /// Returns a page taken before.
    void give(std::uint32_t page) {
        const auto index = page - 1;
        if (page == 0 || index / 64 >= words_.size() || !(words_[index / 64] >> (index % 64) & 1))
            throw std::invalid_argument("Page was not taken");
        words_[index / 64] &= ~(std::uint64_t(1) << (index % 64));
        --used_;
    }
    /// Returns the word the next search starts from.
    std::uint32_t cursor() const { return cursor_; }
};

/// Process-wide page-number reservation pool shared across graphs, which may live on different threads.
///
/// Chooses pages as ``PageBitmap`` does.
class PagePool {
    std::mutex mutex_;
    PageBitmap pages_;
public:
    /// Returns the process-wide shared ``PagePool`` instance.
    static PagePool& shared() { static PagePool pool; return pool; }
    /// Reserves and returns a page number.
    std::uint32_t take() {
        std::lock_guard lock(mutex_);
        return pages_.take();
    }
    /// Returns a previously taken page number back to the pool.
    void give(std::uint32_t page) {
        std::lock_guard lock(mutex_);
        pages_.give(page);
    }
};
}
