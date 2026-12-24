// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  graph_tag.h
//  Created by erhusoft on 2026-12-24.

#pragma once
#include <cstdint>
#include <deque>
#include <mutex>
#include <stdexcept>
namespace atg {
/// The 16-bit tag that the identities of a ``Graph`` have, for as long as the graph lives.
///
/// Another graph can have it later, once there are none left that nobody has had. Its slots begin then with a generation
/// that no slot of the graphs before it got to, so an identity of theirs never names something of the new one.
class GraphTag {
    struct Free {
        std::uint16_t value;
        std::uint16_t firstGeneration;
    };
    struct Pool {
        std::mutex mutex;
        std::uint32_t next = 1;
        /// The one that has been free for longest goes first.
        std::deque<Free> free;
    };
    /// It is never destroyed: a graph may go after the static objects.
    static Pool& pool() { static auto* pool = new Pool; return *pool; }
    static Free take() {
        auto& all = pool();
        std::lock_guard lock(all.mutex);
        if (all.next <= UINT16_MAX) return {static_cast<std::uint16_t>(all.next++), 1};
        if (all.free.empty()) throw std::overflow_error("Graph tag space exhausted");
        const auto oldest = all.free.front();
        all.free.pop_front();
        return oldest;
    }
    const Free tag_ = take();
    std::uint16_t lastGeneration_ = tag_.firstGeneration;
public:
    GraphTag() = default;
    GraphTag(const GraphTag&) = delete;
    GraphTag& operator=(const GraphTag&) = delete;
    ~GraphTag() {
        // With no generation left it is of no use any more.
        if (lastGeneration_ == UINT16_MAX) return;
        auto& all = pool();
        std::lock_guard lock(all.mutex);
        all.free.push_back({tag_.value, static_cast<std::uint16_t>(lastGeneration_ + 1)});
    }
    /// The tag. It is not zero.
    operator std::uint16_t() const { return tag_.value; }
    /// The generation that the slots of the graph begin with.
    std::uint16_t firstGeneration() const { return tag_.firstGeneration; }
    /// Notes that a slot of the graph has used `generation`.
    void hasUsed(std::uint16_t generation) { if (generation > lastGeneration_) lastGeneration_ = generation; }
};
}
