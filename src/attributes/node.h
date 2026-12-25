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
    /// Whether it was read since the rule last ran to its end. The ones that were not go when it does.
    bool read = false;
    bool changed = true, always = false, prefetches = true;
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
enum class NodeKind : std::uint8_t {
    /// Standard input, external, or rule attribute.
    direct,
    /// Immutable byte-offset or slice projection over another attribute.
    offset,
    /// Mutable indirect attribute forwarding reads to a redirectable source.
    indirect
};
/// Where a part of a value begins when it is not known, because it is not some bytes of it.
inline constexpr std::size_t unknownStart = SIZE_MAX;
/// Leaves in `part` what an attribute shows of `whole`, the value of its source. What it leaves may point into `whole`.
using TakePart = std::function<void(const std::any& whole, std::any& part)>;
/// What an indirect attribute follows when its source is given as an offset: a part of the value of what is behind the
/// offset, which may outlive it.
struct Part {
    /// The offset that was given. It may no longer exist.
    Id given;
    std::size_t start = 0;
    bool fullRange = true;
    /// Null for all of the value.
    TakePart take;
    std::function<bool(const std::any&, const std::any&)> equal;

    bool isSame(const Part& other) const {
        return given == other.given || (start != unknownStart && start == other.start && fullRange == other.fullRange);
    }
};
/// What only an offset or an indirect attribute has. It has no value of its own: it shows that of its source, so nothing
/// that its source let go of lives on for it.
struct Projection {
    /// What an offset takes of the value of its source, or null for all of it.
    TakePart take;
    /// Where `take` leaves it each time that it is read. It is good only until the value of the source changes.
    mutable std::any seen;
    Id initialSource, dependency;
    /// What an indirect attribute follows of its source and of its first one, or null if it is all of it.
    std::shared_ptr<const Part> part, initialPart;
    /// Where an offset begins in its source.
    std::size_t start = unknownStart;
    /// Whether what is seen already has another version than the last time it was read, so that it need not be compared.
    bool hasChanged = false;
    /// Whether any change of the source counts, and not only one in the part that is seen.
    bool fullRange = false;
    /// Whether it has been read. Before that it counts as without a value.
    bool isKnown = false;

    Projection() = default;
    explicit Projection(TakePart take) : take(std::move(take)) {}
    const TakePart& taker() const { return part ? part->take : take; }
    /// What is seen when the value of the source is `whole`, left in `place` unless it is all of it.
    const std::any& of(const std::any& whole, std::any& place) const {
        const auto& taken = taker();
        if (!taken) return whole;
        taken(whole, place);
        return place;
    }
};
/// What few attributes have.
struct NodeExtras {
    std::any body;
    std::vector<std::pair<std::uint64_t, std::function<void()>>> observers;
};
/// Internal node storage record held inside ``NodeTable``.
///
/// A graph has one for each attribute, so what few attributes use is apart.
struct Node {
    Id id, owner, source;
    std::uint64_t version = 0;
    /// When it was made, or last got or lost all its flags, which is what the others of its page go by.
    std::uint64_t listSequence = 0;
    std::type_index type{typeid(void)};
    NodeKind kind = NodeKind::direct;
    std::uint8_t flags = 0;
    bool needsInitialUpdate = false;
    bool dirty = false, force = false, pendingView = false, reused = false, bodyModified = false;
    bool requiresMainThread = false, mainThreadDirty = false, mainRef = false;
    /// Whether its value is as good in any thread, so that it never carries a main-thread reference.
    bool isAsync = false;
    /// Set once a projection reads this node, so propagation can skip the projection scan otherwise.
    bool hasOffsetReaders = false;
    /// Set once a reader records this node without prefetching it, so propagation can skip those edges otherwise.
    bool hasUnprefetchedReaders = false;
    /// Sticky bit set when this node records an input (or indirect source) from another graph context.
    bool hasCrossContextInput = false;
    /// Whether the last update was cancelled while retaining its provisional value.
    bool cancelledUpdate = false;
    std::any value;
    std::function<RuleTask(Context&)> evaluate;
    std::function<bool(const std::any&, const std::any&)> equal;
    /// Input edges in runs sorted by source address; ``inputRuns`` holds where each run after the first starts.
    std::vector<InputEdge> inputs;
    std::vector<std::uint32_t> inputRuns;
    std::vector<Id> outputs;
    // Consumers of this node or any of its immutable projections, in output-slot order.
    OutputSlots terminalOutputs;
    Block reservation, valueReservation, inputBlock, outputBlock;
    std::uint32_t inputCapacity = 0, outputCapacity = 0;
    Layout valueLayout;
    /// Not null in an attribute that is not direct.
    std::unique_ptr<Projection> projection;
    std::unique_ptr<NodeExtras> extras;

    /// Whether it has a value, or is a view that has been read.
    bool hasValue() const { return kind == NodeKind::direct ? value.has_value() : projection->isKnown; }
    Id dependency() const { return projection ? projection->dependency : Id{}; }
    NodeExtras& more() {
        if (!extras) extras = std::make_unique<NodeExtras>();
        return *extras;
    }
};
}
