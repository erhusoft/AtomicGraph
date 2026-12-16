// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  pool.h
//  Created by erhusoft on 2026-12-13.

#pragma once
#include <cstdint>
#include <mutex>
#include <set>
#include <stdexcept>
namespace atg {
/// Process-wide page-number reservation pool shared across graphs, which may live on different threads.
///
/// Reuses the lowest-numbered freed page first.
class PagePool {
    std::mutex mutex_;
    std::uint32_t next_ = 1;
    std::set<std::uint32_t> free_;
public:
    /// Returns the process-wide shared ``PagePool`` instance.
    static PagePool& shared() { static PagePool pool; return pool; }
    /// Reserves and returns the lowest available page number.
    std::uint32_t take() {
        std::lock_guard lock(mutex_);
        if (!free_.empty()) {
            auto page = *free_.begin(); free_.erase(free_.begin()); return page;
        }
        if (next_ == UINT32_MAX / 512) throw std::overflow_error("Page space exhausted");
        return next_++;
    }
    /// Returns a previously taken page number back to the pool.
    void give(std::uint32_t page) {
        std::lock_guard lock(mutex_);
        free_.insert(page);
    }
};
}
