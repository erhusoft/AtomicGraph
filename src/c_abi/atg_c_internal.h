// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  atg_c_internal.h
//  Created by erhusoft on 2026-12-13.

#pragma once
#include <atomic>
#include "atomicgraph/atg_c.h"
#include "rules/context.h"
#include "subgraphs/context.h"
#include "subgraphs/graph.h"
#include <cstdlib>
#include <cstddef>
#include <cstring>
#include <exception>
#include <memory>
#include <new>
#include <optional>
#include <stdexcept>
#include <string>
#include <unordered_map>
#include <utility>
#include <vector>

namespace atg_c_abi {

inline thread_local std::string gLastError;

inline atg_status_t setError(atg_status_t status, const char* msg) noexcept {
    try {
        gLastError = msg ? msg : "";
    } catch (...) {
    }
    return status;
}

inline atg_status_t setError(atg_status_t status, const std::string& msg) noexcept {
    try {
        gLastError = msg;
    } catch (...) {
    }
    return status;
}

inline atg_status_t translateException(const std::exception& ex) noexcept {
    const std::string msg = ex.what();
    if (msg.find("Graph invalidated") != std::string::npos)
        return setError(ATG_ERR_GRAPH_INVALIDATED, msg);
    if (msg.find("cycle") != std::string::npos || msg.find("Cycle") != std::string::npos)
        return setError(ATG_ERR_CYCLE, msg);
    if (msg.find("Cannot write a value with readers during evaluation") != std::string::npos)
        return setError(ATG_ERR_WRITE_DURING_UPDATE, msg);
    if (msg.find("has no value") != std::string::npos)
        return setError(ATG_ERR_NO_VALUE, msg);
    if (msg.find("out of range") != std::string::npos)
        return setError(ATG_ERR_OUT_OF_RANGE, msg);
    if (msg.find("type") != std::string::npos || msg.find("Type") != std::string::npos)
        return setError(ATG_ERR_TYPE_MISMATCH, msg);
    if (msg.find("Invalid") != std::string::npos || msg.find("Stale") != std::string::npos ||
        msg.find("dead") != std::string::npos || msg.find("Cannot invalidate root") != std::string::npos)
        return setError(ATG_ERR_INVALID_HANDLE, msg);
    return setError(ATG_ERR_INTERNAL, msg);
}

struct TypeRecord {
    atg_type_id_t id = ATG_TYPE_NIL;
    std::size_t size = 0;
    std::uint32_t align = 1;
    std::uint32_t flags = ATG_TYPE_FLAG_NONE;
    /// Set while the comparison layout is being built; the adapter clears it from another thread.
    std::atomic<bool> layoutPending{false};
    /// One bit per comparison mode that has not made its first comparison yet.
    mutable std::atomic<std::uint8_t> coldModes{0};
    std::string name;
    atg_copy_init_fn copy_init = nullptr;
    atg_destroy_value_fn destroy = nullptr;
    atg_equal_fn equal = nullptr;
    atg_equal_in_mode_fn equal_in_mode = nullptr;
    atg_equal_in_range_fn equal_in_range = nullptr;
    void* type_ctx = nullptr;
    atg_destroy_ctx_fn destroy_ctx = nullptr;
    atg_move_init_fn move_init = nullptr;

    ~TypeRecord() {
        if (destroy_ctx && type_ctx) destroy_ctx(type_ctx);
    }

    bool isPOD() const noexcept { return (flags & ATG_TYPE_FLAG_POD) != 0; }

    void copyInit(void* dst, const void* src) const {
        if (size == 0) return;
        if (copy_init) copy_init(dst, src, type_ctx);
        else std::memcpy(dst, src, size);
    }

    /// Leaves nothing in `src`.
    void moveInit(void* dst, void* src) const {
        if (size == 0) return;
        if (move_init) {
            move_init(dst, src, type_ctx);
        } else {
            copyInit(dst, src);
            destroyValue(src);
        }
    }

    void destroyValue(void* ptr) const noexcept {
        if (size == 0 || !ptr) return;
        if (destroy) destroy(ptr, type_ctx);
    }

    bool valuesEqual(const void* lhs, const void* rhs, atg_compare_mode_t mode) const {
        if (size == 0) return true;
        // Native compares by bytes while the layout of the type is not ready (`TypeDescriptorCache::fetch` queues it).
        if (layoutPending.load(std::memory_order_acquire)) return std::memcmp(lhs, rhs, size) == 0;
        const auto bit = static_cast<std::uint8_t>(1u << (static_cast<unsigned>(mode) & 7u));
        if (coldModes.load(std::memory_order_acquire) & bit) {
            coldModes.fetch_and(static_cast<std::uint8_t>(~bit), std::memory_order_acq_rel);
            return std::memcmp(lhs, rhs, size) == 0;
        }
        if (equal_in_mode) {
            // Only an `==` may tell apart two plain values with the same bytes, and that mode is the one that uses it.
            if (isPOD() && mode != ATG_COMPARE_EQUATABLE_ALWAYS && std::memcmp(lhs, rhs, size) == 0) return true;
            return equal_in_mode(lhs, rhs, mode, type_ctx);
        }
        switch (mode) {
        case ATG_COMPARE_BITWISE:
            return std::memcmp(lhs, rhs, size) == 0;
        case ATG_COMPARE_INDIRECT:
            if (!isPOD() && equal) return equal(lhs, rhs, type_ctx);
            return std::memcmp(lhs, rhs, size) == 0;
        case ATG_COMPARE_EQUATABLE_UNLESS_POD:
            if (isPOD()) return std::memcmp(lhs, rhs, size) == 0;
            if (equal) return equal(lhs, rhs, type_ctx);
            return std::memcmp(lhs, rhs, size) == 0;
        case ATG_COMPARE_EQUATABLE_ALWAYS:
            if (equal) return equal(lhs, rhs, type_ctx);
            return std::memcmp(lhs, rhs, size) == 0;
        case ATG_COMPARE_AS_WHOLE:
            break;
        }
        return std::memcmp(lhs, rhs, size) == 0;
    }

    /// Whether two parts are equal as the type compares them inside of its values. `lhs` and `rhs` are the values.
    /// - Parameter part: The type of the parts, which decides if this one cannot.
    bool partsEqual(const void* lhs, const void* rhs, std::size_t offset, const TypeRecord& part,
                    atg_compare_mode_t mode) const {
        const auto* first = static_cast<const std::byte*>(lhs) + offset;
        const auto* second = static_cast<const std::byte*>(rhs) + offset;
        if (part.size == 0) return true;
        if (layoutPending.load(std::memory_order_acquire)) return std::memcmp(first, second, part.size) == 0;
        if (equal_in_range) return equal_in_range(lhs, rhs, offset, part.size, mode, type_ctx);
        return part.valuesEqual(first, second, mode);
    }
};

/// A value of the graph, or a part of one: that is not a copy, but where it is in the other.
struct CValue {
    /// Of the graph that has the value, which keeps its types until its values are gone.
    const TypeRecord* type = nullptr;
    atg_compare_mode_t mode = ATG_COMPARE_EQUATABLE_UNLESS_POD;
    /// Whether it is a part, which `inlineBuffer` then tells where it is.
    bool isPart = false;
    void* ptr = nullptr;
    alignas(std::max_align_t) std::byte inlineBuffer[32];

    bool canStoreInline() const noexcept {
        return type && type->size <= sizeof(inlineBuffer) &&
               type->align <= alignof(std::max_align_t) &&
               type->align != 0 && (type->align & (type->align - 1)) == 0;
    }

    bool isInline() const noexcept { return ptr == inlineBuffer; }

    void copyFrom(const void* source) {
        if (!type || type->size == 0 || !source) return;
        if (canStoreInline()) {
            type->copyInit(inlineBuffer, source);
            ptr = inlineBuffer;
            return;
        }
        void* allocation = ::operator new(type->size, std::align_val_t{type->align});
        try {
            type->copyInit(allocation, source);
        } catch (...) {
            ::operator delete(allocation, std::align_val_t{type->align});
            throw;
        }
        ptr = allocation;
    }

    /// Takes the value of `source`, which holds nothing afterwards.
    void moveFrom(void* source) {
        if (!type || type->size == 0 || !source) return;
        void* place = canStoreInline() ? inlineBuffer
                                       : ::operator new(type->size, std::align_val_t{type->align});
        type->moveInit(place, source);
        ptr = place;
    }

    struct Moving {};

    /// Where a part is.
    struct Place {
        const TypeRecord* whole;
        /// Of the whole.
        atg_compare_mode_t mode;
        std::size_t offset;
    };

    Place place() const noexcept {
        if (!isPart) return {type, mode, 0};
        Place place;
        std::memcpy(&place, inlineBuffer, sizeof(place));
        return place;
    }

    /// Becomes the part of `whole` at `offset`, for as long as that is where it is.
    void show(const CValue& whole, const TypeRecord* partType, atg_compare_mode_t partMode, std::size_t offset) {
        auto place = whole.place();
        place.offset += offset;
        reset();
        type = partType;
        mode = partMode;
        isPart = true;
        ptr = whole.ptr ? static_cast<std::byte*>(whole.ptr) + offset : nullptr;
        std::memcpy(inlineBuffer, &place, sizeof(place));
    }

    CValue() = default;

    CValue(const TypeRecord* t, atg_compare_mode_t m, void* src, Moving) : type(t), mode(m) {
        moveFrom(src);
    }

    CValue(const TypeRecord* t, atg_compare_mode_t m, const void* src) : type(t), mode(m) {
        copyFrom(src);
    }

    /// The copy of a part is a value of its own.
    CValue(const CValue& other)
        : type(other.type), mode(other.mode == ATG_COMPARE_AS_WHOLE ? other.place().mode : other.mode) {
        copyFrom(other.ptr);
    }

    CValue(CValue&& other) : type(other.type), mode(other.mode) {
        if (other.isPart) {
            takePart(other);
        } else if (other.isInline()) {
            moveFrom(other.ptr);
            other.ptr = nullptr;
        } else {
            ptr = std::exchange(other.ptr, nullptr);
        }
    }

    CValue& operator=(const CValue& other) {
        if (this == &other) return *this;
        CValue copy(other);
        *this = std::move(copy);
        return *this;
    }

    CValue& operator=(CValue&& other) {
        if (this == &other) return *this;
        reset();
        mode = other.mode;
        type = other.type;
        if (other.isPart) {
            takePart(other);
        } else if (other.isInline()) {
            moveFrom(other.ptr);
            other.ptr = nullptr;
        } else {
            ptr = std::exchange(other.ptr, nullptr);
        }
        return *this;
    }

    ~CValue() { reset(); }

    void reset() noexcept {
        if (ptr && type && !isPart) {
            type->destroyValue(ptr);
            if (!isInline()) ::operator delete(ptr, std::align_val_t{type->align});
        }
        ptr = nullptr;
        isPart = false;
    }

    bool operator==(const CValue& other) const {
        if (!type || !other.type || type->id != other.type->id) return false;
        if (!ptr || !other.ptr) return ptr == other.ptr;
        if (mode != ATG_COMPARE_AS_WHOLE) return type->valuesEqual(ptr, other.ptr, mode);
        const auto [whole, wholeMode, offset] = place();
        return whole->partsEqual(static_cast<const std::byte*>(ptr) - offset,
                                 static_cast<const std::byte*>(other.ptr) - offset, offset, *type, wholeMode);
    }

private:
    void takePart(CValue& other) noexcept {
        isPart = true;
        ptr = std::exchange(other.ptr, nullptr);
        std::memcpy(inlineBuffer, other.inlineBuffer, sizeof(Place));
    }
};

struct RuleCtxHolder {
    void* ctx = nullptr;
    atg_destroy_ctx_fn destroy = nullptr;
    ~RuleCtxHolder() {
        if (destroy && ctx) destroy(ctx);
    }
};

inline atg::Id toId(uint64_t raw) noexcept { return atg::Id::fromRaw(raw); }

/// What the C ABI knows of each attribute of a graph beyond its node.
///
/// There is one record per node slot. The graph reuses the slots of the nodes that die, and with them their records,
/// so the table is never larger than the most nodes that were alive at once.
class AttributeTable {
public:
    struct Record {
        std::uint64_t attribute = 0;
        atg_type_id_t type = ATG_TYPE_NIL;
        atg_compare_mode_t mode = ATG_COMPARE_EQUATABLE_UNLESS_POD;
        bool readOnly = false;
    };

    /// The record of `attribute`, or null if it was never recorded or a later one took its slot.
    /// It is valid until the next call to `record`. A dead attribute may still be found: ask the graph if it lives.
    const Record* find(std::uint64_t attribute) const noexcept {
        const auto index = toId(attribute).index();
        if (index >= records_.size() || records_[index].attribute != attribute) return nullptr;
        return &records_[index];
    }

    void record(std::uint64_t attribute, atg_type_id_t type, atg_compare_mode_t mode, bool readOnly = false) {
        const auto index = toId(attribute).index();
        if (index >= records_.size()) records_.resize(std::size_t{index} + 1);
        records_[index] = Record{attribute, type, mode, readOnly};
    }

    std::size_t size() const noexcept { return records_.size(); }

private:
    std::vector<Record> records_;
};

inline atg::CounterQueryType toCounterQuery(atg_counter_query_t q) noexcept {
    switch (q) {
    case ATG_COUNTER_NODES: return atg::CounterQueryType::nodes;
    case ATG_COUNTER_TRANSACTIONS: return atg::CounterQueryType::transactions;
    case ATG_COUNTER_UPDATES: return atg::CounterQueryType::updates;
    case ATG_COUNTER_CHANGES: return atg::CounterQueryType::changes;
    case ATG_COUNTER_CONTEXT_ID: return atg::CounterQueryType::contextID;
    case ATG_COUNTER_GRAPH_ID: return atg::CounterQueryType::graphID;
    case ATG_COUNTER_CONTEXT_THREAD_UPDATING: return atg::CounterQueryType::contextThreadUpdating;
    case ATG_COUNTER_THREAD_UPDATING: return atg::CounterQueryType::threadUpdating;
    case ATG_COUNTER_CONTEXT_NEEDS_UPDATE: return atg::CounterQueryType::contextNeedsUpdate;
    case ATG_COUNTER_SUBGRAPHS: return atg::CounterQueryType::subgraphs;
    case ATG_COUNTER_CREATED_SUBGRAPHS: return atg::CounterQueryType::createdSubgraphs;
    case ATG_COUNTER_MAIN_THREAD_UPDATES: return atg::CounterQueryType::mainThreadUpdates;
    case ATG_COUNTER_CREATED_NODES: return atg::CounterQueryType::createdNodes;
    case ATG_COUNTER_NEEDS_UPDATE: return atg::CounterQueryType::needsUpdate;
    case ATG_COUNTER_EDGES: return atg::CounterQueryType::edges;
    case ATG_COUNTER_INVALIDATIONS: return atg::CounterQueryType::invalidations;
    }
    return atg::CounterQueryType::nodes;
}

inline atg_string_t makeOwnedString(const std::string& s) {
    char* buf = static_cast<char*>(std::malloc(s.size() + 1));
    if (!buf) throw std::bad_alloc();
    std::memcpy(buf, s.data(), s.size());
    buf[s.size()] = '\0';
    return atg_string_t{buf, s.size()};
}

} // namespace atg_c_abi

using namespace atg_c_abi;

struct atg_graph {
    // Declared before `graph` so TypeRecord lifetimes outlive all CValue instances in `graph`.
    std::vector<std::unique_ptr<atg_c_abi::TypeRecord>> types;
    // Type-erased owner of the installed native trace table context.
    std::shared_ptr<void> nativeTableHolder;
    atg_c_abi::AttributeTable attributes;
    atg::Graph graph;

    void setDeadline(int64_t deadline_ns);
    int64_t deadline() const;

    const atg_c_abi::TypeRecord* findType(atg_type_id_t tid) const noexcept {
        if (tid == ATG_TYPE_NIL || tid > types.size()) return nullptr;
        return types[tid - 1].get();
    }
};

struct atg_context {
    atg_graph_t* owner = nullptr;
    std::shared_ptr<atg::GraphContext> ctx;
};

struct atg_eval_ctx {
    atg_graph_t* owner = nullptr;
    atg::Id selfId;
    const atg_c_abi::TypeRecord* outputType = nullptr;
    atg_compare_mode_t outputMode = ATG_COMPARE_EQUATABLE_UNLESS_POD;
    /// Null when it is not the rule of the attribute that runs.
    atg::Context* context = nullptr;
    bool hasGivenOutput = false;
    std::unordered_map<std::uint64_t, CValue> polled;
    bool isResumable = false;
};

namespace atg_c_abi {

/// The rule of an attribute: the functions and the context it was made with, and the type of what it gives.
struct RuleRecord : RuleCtxHolder {
    atg_graph_t* graph = nullptr;
    const TypeRecord* type = nullptr;
    /// Runs the rule at once. Null in a rule that can wait for its inputs, which has `resume`.
    atg_rule_eval_fn eval = nullptr;
    atg_resumable_rule_fn resume = nullptr;
    /// Gives what to go on with if it needs itself before it has a value. It may be null.
    atg_rule_initial_value_fn initialValue = nullptr;
    atg_compare_mode_t mode = ATG_COMPARE_EQUATABLE_UNLESS_POD;
};

/// What ``RuleRecord::initialValue`` gives for an attribute, if it has a rule and gives something.
std::any initialValue(const atg::Graph& graph, atg::Id id);

/// What an attribute runs to update itself. It is small enough for the attribute to have it inside.
/// Whether the descriptor of a rule, of `size` bytes, is of this version or of one that has all that is needed.
template<class Desc> bool isDescriptor(uint32_t size) {
    return size >= offsetof(Desc, initial_in_cycle);
}

struct RuleFunction {
    std::shared_ptr<RuleRecord> record;
    /// Bits of `atg_rule_threads_t`.
    uint32_t threads = ATG_RULE_MAIN_THREAD;

    template<class Desc> RuleFunction(atg_graph_t* graph, const TypeRecord* type, const Desc& desc)
        : record(std::make_shared<RuleRecord>()) {
        record->ctx = desc.rule_ctx;
        record->destroy = desc.destroy_ctx;
        record->graph = graph;
        record->type = type;
        record->mode = desc.compare_mode;
        if (desc.struct_size >= offsetof(Desc, threads)) record->initialValue = desc.initial_in_cycle;
        if (desc.struct_size >= offsetof(Desc, threads) + sizeof(desc.threads)) threads = desc.threads;
    }

    atg::RuleTask operator()(atg::Context& context) const;
};

/// What a rule takes by itself in the page of its attribute.
template<class Desc> atg::Layout bodyLayout(const Desc& desc) {
    if constexpr (requires { desc.body_alignment; })
        if (desc.struct_size >= sizeof(Desc) && desc.body_alignment) return {desc.body_size, desc.body_alignment};
    return {16, 8};
}

/// Tells the graph in which threads a rule can run.
inline void declareThreads(atg::Graph& graph, atg::Id rule, uint32_t threads) {
    if (threads & ATG_RULE_ASYNC) graph.setAsync(rule);
    if (!(threads & ATG_RULE_ANY_THREAD)) graph.requireMainThread(rule, true);
}

inline atg::Layout layout(const TypeRecord& type) noexcept {
    return {type.size, type.align, false, type.isPOD()};
}

} // namespace atg_c_abi
