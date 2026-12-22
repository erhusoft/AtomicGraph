// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  node.h
//  Created by erhusoft on 2026-12-13.

#pragma once
#include "attributes/attribute.h"
#include "rules/task.h"
#include "pages/zone.h"
#include <algorithm>
#include <any>
#include <functional>
#include <memory>
#include <typeindex>
#include <vector>
namespace atg {
/// Directed dependency edge recorded on a consumer node pointing to its upstream `source`.
struct InputEdge {
    Id source;
    std::uint64_t seen = 0;
    bool read = false, changed = true, always = false, keepForNextRun = false, prefetches = true;
    Id outputTarget;
};
struct OutputEdge {
    Id reader;
    Id input;
    bool operator==(const OutputEdge&) const = default;
};
/// Propagation slots of a producer, in slot order. Most producers have a single reader,
/// so the first slot is stored inline and only larger lists allocate.
class OutputSlots {
public:
    OutputSlots() = default;
    OutputSlots(const OutputSlots& other) { *this = other; }
    OutputSlots(OutputSlots&&) noexcept = default;
    OutputSlots& operator=(const OutputSlots& other) {
        if (this == &other) return *this;
        size_ = 0;
        for (const auto& slot : other) push_back(slot);
        return *this;
    }
    OutputSlots& operator=(OutputSlots&&) noexcept = default;

    std::size_t size() const { return size_; }
    bool empty() const { return size_ == 0; }
    OutputEdge* begin() { return data(); }
    OutputEdge* end() { return data() + size_; }
    const OutputEdge* begin() const { return data(); }
    const OutputEdge* end() const { return data() + size_; }
    OutputEdge& back() { return data()[size_ - 1]; }
    void pop_back() { --size_; }
    void push_back(const OutputEdge& slot) {
        if (size_ == capacity()) grow();
        data()[size_++] = slot;
    }

private:
    OutputEdge* data() { return heap_ ? heap_.get() : &inline_; }
    const OutputEdge* data() const { return heap_ ? heap_.get() : &inline_; }
    std::uint32_t capacity() const { return heap_ ? heapCapacity_ : 1; }
    void grow() {
        const std::uint32_t next = capacity() * 2;
        auto storage = std::make_unique<OutputEdge[]>(next);
        std::copy(begin(), end(), storage.get());
        heap_ = std::move(storage);
        heapCapacity_ = next;
    }

    std::uint32_t size_ = 0, heapCapacity_ = 0;
    OutputEdge inline_{};
    std::unique_ptr<OutputEdge[]> heap_;
};
static_assert(sizeof(OutputSlots) <= 32);
class Context;
/// Classification of a node in the graph.
enum class NodeKind {
    /// Standard input, external, or rule attribute.
    direct,
    /// Immutable byte-offset or slice projection over another attribute.
    offset,
    /// Mutable indirect attribute forwarding reads to a redirectable source.
    indirect
};
/// Internal node storage record held inside ``NodeTable``.
struct Node {
    Id id, owner;
    NodeKind kind = NodeKind::direct;
    Id source, initialSource, dependency;
    std::function<std::any(const std::any&)> project;
    std::any value, body, observed;
    bool sticky = false, fullRange = false, needsInitialUpdate = false;
    std::uint8_t flags = 0;
    std::uint64_t flagSequence = 0;
    std::type_index type{typeid(void)};
    std::function<bool(const std::any&, const std::any&)> equal;
    Block reservation, valueReservation, inputBlock, outputBlock;
    std::size_t inputCapacity = 0, outputCapacity = 0;
    /// Input edges in runs sorted by source address; ``inputRuns`` holds where each run after the first starts.
    std::vector<InputEdge> inputs;
    std::vector<std::uint32_t> inputRuns;
    std::vector<Id> outputs;
    // Consumers of this node or any of its immutable projections, in output-slot order.
    OutputSlots terminalOutputs;
    std::uint64_t version = 0;
    bool dirty = false, force = false, pendingView = false, reused = false, selfModified = false, bodyModified = false;
    bool requiresMainThread = false, mainThreadDirty = false, mainRef = false;
    /// Set once a projection reads this node, so propagation can skip the projection scan otherwise.
    bool hasOffsetReaders = false;
    /// Set once a reader records this node without prefetching it, so propagation can skip those edges otherwise.
    bool hasUnprefetchedReaders = false;
    /// Sticky bit set when this node records an input (or indirect source) from another graph context.
    bool hasCrossContextInput = false;
    /// Whether the last update was cancelled while retaining its provisional value.
    bool cancelledUpdate = false;
    Layout valueLayout;
    std::function<RuleTask(Context&)> evaluate;
    std::vector<std::pair<std::uint64_t, std::function<void()>>> valueObservers;
};
}
