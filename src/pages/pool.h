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
    static constexpr std::uint64_t kFull = ~std::uint64_t(0);
    std::vector<std::uint64_t> words_;
    /// One bit per word of ``words_``, set while that word has a free page.
    std::vector<std::uint64_t> open_;
    std::uint32_t used_ = 0, cursor_ = 0, openWords_ = 0;
    /// Returns how many words lie from `from` to the next word with room, going round; `count` if none.
    std::uint32_t distanceToOpen(std::uint32_t from, std::uint32_t count) const {
        auto scan = [&](std::uint32_t begin, std::uint32_t end) -> std::uint32_t {
            for (auto i = begin; i < end;) {
                if (auto bits = open_[i / 64] >> (i % 64)) {
                    auto found = i + static_cast<std::uint32_t>(std::countr_zero(bits));
                    return found < end ? found : end;
                }
                i = (i / 64 + 1) * 64;
            }
            return end;
        };
        auto found = scan(from, count);
        if (found < count) return found - from;
        found = scan(0, from);
        return found < from ? count - from + found : count;
    }
    /// Stores a word and keeps its bit in ``open_`` in step.
    void setWord(std::uint32_t word, std::uint64_t bits) {
        const bool wasOpen = words_[word] != kFull, isOpen = bits != kFull;
        words_[word] = bits;
        if (wasOpen == isOpen) return;
        if (isOpen) { open_[word / 64] |= std::uint64_t(1) << (word % 64); ++openWords_; }
        else { open_[word / 64] &= ~(std::uint64_t(1) << (word % 64)); --openWords_; }
    }
public:
    /// Reserves a page and returns its number, counted from 1.
    std::uint32_t take() {
        const auto count = static_cast<std::uint32_t>(words_.size());
        std::uint64_t index = std::uint64_t(count) * 64;
        if (used_ + 1 <= std::uint64_t(count) * 64) {
            // The literal search visits one word a step from a base word, and each word with room becomes the
            // base, so after a hit at step `s` the next visit lies `s + 1` words further on. With room in every
            // word each step is a hit and the last visit is `cursor + count * (count - 1) / 2`, taken directly.
            // Otherwise the steps are followed one by one, skipping each stretch of full words at once.
            if (openWords_ == count) {
                auto word = static_cast<std::uint32_t>(
                    (cursor_ + std::uint64_t(count) * (count - 1) / 2) % count);
                index = std::uint64_t(word) * 64 + std::countr_zero(~words_[word]);
                cursor_ = word;
            } else {
                std::uint32_t step = 0, word = cursor_;
                while (step < count) {
                    if (words_[word] != kFull) {
                        index = std::uint64_t(word) * 64 + std::countr_zero(~words_[word]);
                        cursor_ = word;
                        if (++step == count) break;
                        word += step; if (word >= count) word -= count;
                        continue;
                    }
                    auto distance = distanceToOpen(word, count);
                    if (distance >= count - step) break;
                    step += distance;
                    word += distance; if (word >= count) word -= count;
                }
            }
        }
        if (index / 64 == words_.size()) {
            if (index / 64 >= UINT32_MAX / 512 / 64) throw std::overflow_error("Page space exhausted");
            words_.push_back(kFull);
            if (open_.size() * 64 < words_.size()) open_.push_back(0);
            setWord(static_cast<std::uint32_t>(words_.size() - 1), 0);
        }
        const auto word = static_cast<std::uint32_t>(index / 64);
        setWord(word, words_[word] | std::uint64_t(1) << (index % 64));
        ++used_;
        return static_cast<std::uint32_t>(index + 1);
    }
    /// Returns a page taken before.
    void give(std::uint32_t page) {
        const auto index = page - 1;
        if (page == 0 || index / 64 >= words_.size() || !(words_[index / 64] >> (index % 64) & 1))
            throw std::invalid_argument("Page was not taken");
        setWord(index / 64, words_[index / 64] & ~(std::uint64_t(1) << (index % 64)));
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
