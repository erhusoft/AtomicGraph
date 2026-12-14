#include "atomicgraph/atg_c.h"
#include "debug/server.h"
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
#include <unordered_set>
#include <utility>
#include <vector>

namespace {

thread_local std::string gLastError;

atg_status_t setError(atg_status_t status, const char* msg) noexcept {
    try {
        gLastError = msg ? msg : "";
    } catch (...) {
    }
    return status;
}

atg_status_t setError(atg_status_t status, const std::string& msg) noexcept {
    try {
        gLastError = msg;
    } catch (...) {
    }
    return status;
}

atg_status_t translateException(const std::exception& ex) noexcept {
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
    std::size_t align = 1;
    std::uint32_t flags = ATG_TYPE_FLAG_NONE;
    std::string name;
    atg_copy_init_fn copy_init = nullptr;
    atg_destroy_value_fn destroy = nullptr;
    atg_equal_fn equal = nullptr;
    void* type_ctx = nullptr;
    atg_destroy_ctx_fn destroy_ctx = nullptr;

    ~TypeRecord() {
        if (destroy_ctx && type_ctx) destroy_ctx(type_ctx);
    }

    bool isPOD() const noexcept { return (flags & ATG_TYPE_FLAG_POD) != 0; }

    void copyInit(void* dst, const void* src) const {
        if (size == 0) return;
        if (copy_init) copy_init(dst, src, type_ctx);
        else std::memcpy(dst, src, size);
    }

    void destroyValue(void* ptr) const noexcept {
        if (size == 0 || !ptr) return;
        if (destroy) destroy(ptr, type_ctx);
    }

    bool valuesEqual(const void* lhs, const void* rhs, atg_compare_mode_t mode) const {
        if (size == 0) return true;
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
        }
        return std::memcmp(lhs, rhs, size) == 0;
    }
};

struct CValue {
    std::shared_ptr<TypeRecord> type;
    atg_compare_mode_t mode = ATG_COMPARE_EQUATABLE_UNLESS_POD;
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

    CValue() = default;

    CValue(std::shared_ptr<TypeRecord> t, atg_compare_mode_t m, const void* src)
        : type(std::move(t)), mode(m) {
        copyFrom(src);
    }

    CValue(const CValue& other) : type(other.type), mode(other.mode) {
        copyFrom(other.ptr);
    }

    CValue(CValue&& other) : type(other.type), mode(other.mode) {
        if (other.isInline()) {
            copyFrom(other.ptr);
            other.reset();
            other.type.reset();
        } else {
            type = std::move(other.type);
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
        if (other.isInline()) {
            type = other.type;
            copyFrom(other.ptr);
            other.reset();
            other.type.reset();
        } else {
            type = std::move(other.type);
            ptr = std::exchange(other.ptr, nullptr);
        }
        return *this;
    }

    ~CValue() { reset(); }

    void reset() noexcept {
        if (ptr && type) {
            type->destroyValue(ptr);
            if (!isInline()) ::operator delete(ptr, std::align_val_t{type->align});
            ptr = nullptr;
        }
    }

    bool operator==(const CValue& other) const {
        if (!type || !other.type || type->id != other.type->id) return false;
        if (!ptr || !other.ptr) return ptr == other.ptr;
        return type->valuesEqual(ptr, other.ptr, mode);
    }
};

struct RuleCtxHolder {
    void* ctx = nullptr;
    atg_destroy_ctx_fn destroy = nullptr;
    ~RuleCtxHolder() {
        if (destroy && ctx) destroy(ctx);
    }
};

atg::Id toId(uint64_t raw) noexcept { return atg::Id::fromRaw(raw); }

} // namespace

struct atg_graph {
    // Declared before `graph` so TypeRecord lifetimes outlive all CValue instances in `graph`.
    std::vector<std::shared_ptr<TypeRecord>> types;
    std::unordered_map<std::uint64_t, atg_type_id_t> attrTypes;
    std::unordered_map<std::uint64_t, atg_compare_mode_t> attrModes;
    std::unordered_set<std::uint64_t> readOnlyAttrs;
    atg::Graph graph;

    std::shared_ptr<TypeRecord> findType(atg_type_id_t tid) const noexcept {
        if (tid == ATG_TYPE_NIL || tid > types.size()) return nullptr;
        return types[tid - 1];
    }
};

struct atg_context {
    atg_graph_t* owner = nullptr;
    std::shared_ptr<atg::GraphContext> ctx;
};

struct atg_eval_ctx {
    atg_graph_t* owner = nullptr;
    atg::Id selfId;
    std::shared_ptr<TypeRecord> outputType;
    atg_compare_mode_t outputMode = ATG_COMPARE_EQUATABLE_UNLESS_POD;
    std::optional<CValue> output;
    std::unordered_map<std::uint64_t, CValue> polled;
    bool isResumable = false;
};

extern "C" {

void atg_abi_version(uint32_t* out_major, uint32_t* out_minor) {
    if (out_major) *out_major = ATG_ABI_VERSION_MAJOR;
    if (out_minor) *out_minor = ATG_ABI_VERSION_MINOR;
}

const char* atg_last_error_message(void) {
    return gLastError.c_str();
}

atg_status_t atg_graph_create(atg_graph_t** out_graph) {
    if (!out_graph) return setError(ATG_ERR_INVALID_ARG, "out_graph is null");
    try {
        *out_graph = new atg_graph();
        gLastError.clear();
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    } catch (...) {
        return setError(ATG_ERR_INTERNAL, "unknown error");
    }
}

void atg_graph_destroy(atg_graph_t* graph) {
    delete graph;
}

atg_status_t atg_graph_invalidate(atg_graph_t* graph) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    try {
        graph->graph.invalidate();
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_graph_root_subgraph(const atg_graph_t* graph, atg_subgraph_id_t* out_root) {
    if (!graph || !out_root) return setError(ATG_ERR_INVALID_ARG, "null argument");
    *out_root = graph->graph.root().raw();
    return ATG_OK;
}

atg_status_t atg_type_register(atg_graph_t* graph, const atg_type_desc_t* desc, atg_type_id_t* out_type) {
    if (!graph || !desc || !out_type) return setError(ATG_ERR_INVALID_ARG, "null argument");
    if (desc->struct_size < sizeof(atg_type_desc_t))
        return setError(ATG_ERR_INVALID_ARG, "invalid atg_type_desc_t struct_size");
    if (desc->align == 0 || (desc->align & (desc->align - 1)) != 0)
        return setError(ATG_ERR_INVALID_ARG, "align must be a non-zero power of two");
    const bool pod = (desc->flags & ATG_TYPE_FLAG_POD) != 0;
    if (!pod && desc->size > 0 && (!desc->copy_init || !desc->destroy))
        return setError(ATG_ERR_INVALID_ARG, "non-POD type requires copy_init and destroy");
    try {
        auto rec = std::make_shared<TypeRecord>();
        rec->id = static_cast<atg_type_id_t>(graph->types.size() + 1);
        rec->size = desc->size;
        rec->align = desc->align;
        rec->flags = desc->flags;
        rec->name = desc->name ? desc->name : "";
        rec->copy_init = desc->copy_init;
        rec->destroy = desc->destroy;
        rec->equal = desc->equal;
        rec->type_ctx = desc->type_ctx;
        rec->destroy_ctx = desc->destroy_ctx;
        graph->types.push_back(std::move(rec));
        *out_type = static_cast<atg_type_id_t>(graph->types.size());
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_subgraph_create(atg_graph_t* graph, atg_subgraph_id_t parent, atg_subgraph_id_t* out_subgraph) {
    if (!graph || !out_subgraph) return setError(ATG_ERR_INVALID_ARG, "null argument");
    if (graph->graph.isInvalidated()) return setError(ATG_ERR_GRAPH_INVALIDATED, "graph is invalidated");
    try {
        auto id = graph->graph.makeSubgraph(toId(parent));
        *out_subgraph = id.raw();
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_subgraph_invalidate(atg_graph_t* graph, atg_subgraph_id_t subgraph) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    if (subgraph == ATG_SUBGRAPH_NIL) return setError(ATG_ERR_INVALID_HANDLE, "nil subgraph");
    try {
        graph->graph.invalidate(toId(subgraph));
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_subgraph_is_valid(const atg_graph_t* graph, atg_subgraph_id_t subgraph, bool* out_valid) {
    if (!graph || !out_valid) return setError(ATG_ERR_INVALID_ARG, "null argument");
    *out_valid = (subgraph != ATG_SUBGRAPH_NIL) && graph->graph.isLive(toId(subgraph));
    return ATG_OK;
}

atg_status_t atg_subgraph_add_child(atg_graph_t* graph, atg_subgraph_id_t parent, atg_subgraph_id_t child, uint8_t tag) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    try {
        graph->graph.addChild(toId(parent), toId(child), tag);
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_subgraph_remove_child(atg_graph_t* graph, atg_subgraph_id_t parent, atg_subgraph_id_t child) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    try {
        graph->graph.removeChild(toId(parent), toId(child));
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_attr_create_input(
    atg_graph_t* graph,
    atg_subgraph_id_t subgraph,
    atg_type_id_t value_type,
    atg_compare_mode_t compare_mode,
    const void* initial_value,
    atg_attr_id_t* out_attr) {
    if (!graph || !out_attr) return setError(ATG_ERR_INVALID_ARG, "null argument");
    if (graph->graph.isInvalidated()) return setError(ATG_ERR_GRAPH_INVALIDATED, "graph is invalidated");
    auto type = graph->findType(value_type);
    if (!type) return setError(ATG_ERR_TYPE_MISMATCH, "unknown value_type");
    if (type->size > 0 && !initial_value)
        return setError(ATG_ERR_INVALID_ARG, "initial_value is null");
    try {
        CValue val(type, compare_mode, initial_value);
        atg::Layout valLayout{type->size, type->align};
        auto attr = graph->graph.input<CValue>(toId(subgraph), std::move(val), atg::Layout{}, valLayout);
        graph->attrTypes[attr.id.raw()] = value_type;
        graph->attrModes[attr.id.raw()] = compare_mode;
        *out_attr = attr.id.raw();
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_attr_create_rule(
    atg_graph_t* graph,
    atg_subgraph_id_t subgraph,
    const atg_rule_desc_t* desc,
    atg_attr_id_t* out_attr) {
    if (!graph || !desc || !out_attr) return setError(ATG_ERR_INVALID_ARG, "null argument");
    if (desc->struct_size < sizeof(atg_rule_desc_t))
        return setError(ATG_ERR_INVALID_ARG, "invalid atg_rule_desc_t struct_size");
    if (!desc->eval) return setError(ATG_ERR_INVALID_ARG, "rule eval callback is null");
    auto type = graph->findType(desc->value_type);
    if (!type) return setError(ATG_ERR_TYPE_MISMATCH, "unknown value_type");
    try {
        auto holder = std::make_shared<RuleCtxHolder>();
        holder->ctx = desc->rule_ctx;
        holder->destroy = desc->destroy_ctx;

        std::optional<CValue> initial;
        if (desc->initial_value) initial.emplace(type, desc->compare_mode, desc->initial_value);

        atg_rule_eval_fn evalFn = desc->eval;
        atg_compare_mode_t mode = desc->compare_mode;
        atg::Layout valLayout{type->size, type->align};

        auto attr = graph->graph.stateful<CValue>(
            toId(subgraph),
            [graph, type, mode, evalFn, holder](atg::Context& c) -> atg::RuleTask {
                atg_eval_ctx ectx;
                ectx.owner = graph;
                ectx.selfId = c.attribute();
                ectx.outputType = type;
                ectx.outputMode = mode;
                ectx.isResumable = false;
                evalFn(&ectx, holder->ctx);
                if (ectx.output.has_value()) co_return std::move(*ectx.output);
                co_return atg::keepValue;
            },
            std::move(initial),
            atg::Layout{16, 8},
            valLayout);

        graph->attrTypes[attr.id.raw()] = desc->value_type;
        graph->attrModes[attr.id.raw()] = desc->compare_mode;
        *out_attr = attr.id.raw();
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_attr_create_resumable_rule(
    atg_graph_t* graph,
    atg_subgraph_id_t subgraph,
    const atg_resumable_rule_desc_t* desc,
    atg_attr_id_t* out_attr) {
    if (!graph || !desc || !out_attr) return setError(ATG_ERR_INVALID_ARG, "null argument");
    if (desc->struct_size < sizeof(atg_resumable_rule_desc_t))
        return setError(ATG_ERR_INVALID_ARG, "invalid atg_resumable_rule_desc_t struct_size");
    if (!desc->resume) return setError(ATG_ERR_INVALID_ARG, "resumable callback is null");
    auto type = graph->findType(desc->value_type);
    if (!type) return setError(ATG_ERR_TYPE_MISMATCH, "unknown value_type");
    try {
        auto holder = std::make_shared<RuleCtxHolder>();
        holder->ctx = desc->rule_ctx;
        holder->destroy = desc->destroy_ctx;

        std::optional<CValue> initial;
        if (desc->initial_value) initial.emplace(type, desc->compare_mode, desc->initial_value);

        atg_resumable_rule_fn resumeFn = desc->resume;
        atg_compare_mode_t mode = desc->compare_mode;
        atg::Layout valLayout{type->size, type->align};

        auto attr = graph->graph.stateful<CValue>(
            toId(subgraph),
            [graph, type, mode, resumeFn, holder](atg::Context& c) -> atg::RuleTask {
                atg_eval_ctx ectx;
                ectx.owner = graph;
                ectx.selfId = c.attribute();
                ectx.outputType = type;
                ectx.outputMode = mode;
                ectx.isResumable = true;
                while (true) {
                    atg_rule_step_t step = resumeFn(&ectx, holder->ctx);
                    if (step.kind == ATG_RULE_STEP_FINISHED) break;
                    if (step.kind != ATG_RULE_STEP_NEEDS_INPUT || step.input == ATG_ATTR_NIL) {
                        throw std::invalid_argument("Invalid resumable rule step");
                    }
                    auto val = co_await c.read(atg::Attribute<CValue>{toId(step.input)});
                    ectx.polled.insert_or_assign(step.input, std::move(val));
                }
                if (ectx.output.has_value()) co_return std::move(*ectx.output);
                co_return atg::keepValue;
            },
            std::move(initial),
            atg::Layout{16, 8},
            valLayout);

        graph->attrTypes[attr.id.raw()] = desc->value_type;
        graph->attrModes[attr.id.raw()] = desc->compare_mode;
        *out_attr = attr.id.raw();
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_attr_get_value(
    atg_graph_t* graph,
    atg_attr_id_t attr,
    atg_type_id_t expected_type,
    void* out_value) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    if (graph->graph.isInvalidated()) return setError(ATG_ERR_GRAPH_INVALIDATED, "graph is invalidated");
    if (attr == ATG_ATTR_NIL) return setError(ATG_ERR_INVALID_HANDLE, "nil attribute");
    auto it = graph->attrTypes.find(attr);
    if (it == graph->attrTypes.end() || !graph->graph.contains(toId(attr)))
        return setError(ATG_ERR_INVALID_HANDLE, "invalid or dead attribute");
    if (it->second != expected_type)
        return setError(ATG_ERR_TYPE_MISMATCH, "expected_type mismatch");
    auto type = graph->findType(expected_type);
    if (!type) return setError(ATG_ERR_TYPE_MISMATCH, "unknown type");
    if (type->size > 0 && !out_value)
        return setError(ATG_ERR_INVALID_ARG, "out_value is null");
    try {
        graph->graph.prefetchValue(toId(attr));
        const auto& stored = graph->graph.stored(atg::Attribute<CValue>{toId(attr)});
        type->copyInit(out_value, stored.ptr);
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_attr_set_value(
    atg_graph_t* graph,
    atg_attr_id_t attr,
    atg_type_id_t expected_type,
    const void* new_value,
    bool* out_changed) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    if (graph->graph.isInvalidated()) return setError(ATG_ERR_GRAPH_INVALIDATED, "graph is invalidated");
    if (attr == ATG_ATTR_NIL) return setError(ATG_ERR_INVALID_HANDLE, "nil attribute");
    auto it = graph->attrTypes.find(attr);
    if (it == graph->attrTypes.end() || !graph->graph.contains(toId(attr)))
        return setError(ATG_ERR_INVALID_HANDLE, "invalid or dead attribute");
    if (it->second != expected_type)
        return setError(ATG_ERR_TYPE_MISMATCH, "expected_type mismatch");
    auto type = graph->findType(expected_type);
    if (!type) return setError(ATG_ERR_TYPE_MISMATCH, "unknown type");
    if (type->size > 0 && !new_value)
        return setError(ATG_ERR_INVALID_ARG, "new_value is null");
    if (graph->readOnlyAttrs.count(attr) != 0)
        return setError(ATG_ERR_INVALID_HANDLE, "cannot write to offset attribute");
    try {
        auto mode = graph->attrModes[attr];
        auto beforeVersion = graph->graph.version(toId(attr));
        CValue val(type, mode, new_value);
        graph->graph.set(atg::Attribute<CValue>{toId(attr)}, std::move(val));
        if (out_changed) *out_changed = (graph->graph.version(toId(attr)) != beforeVersion);
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_eval_read(
    atg_eval_ctx_t* ctx,
    atg_attr_id_t attr,
    atg_type_id_t expected_type,
    void* out_value) {
    if (!ctx || !ctx->owner) return setError(ATG_ERR_INVALID_ARG, "eval ctx is null");
    if (attr == ATG_ATTR_NIL) return setError(ATG_ERR_INVALID_HANDLE, "nil attribute");
    auto* g = ctx->owner;
    auto it = g->attrTypes.find(attr);
    if (it == g->attrTypes.end() || !g->graph.contains(toId(attr)))
        return setError(ATG_ERR_INVALID_HANDLE, "invalid or dead attribute");
    if (it->second != expected_type)
        return setError(ATG_ERR_TYPE_MISMATCH, "expected_type mismatch");
    auto type = g->findType(expected_type);
    if (!type) return setError(ATG_ERR_TYPE_MISMATCH, "unknown type");
    if (type->size > 0 && !out_value)
        return setError(ATG_ERR_INVALID_ARG, "out_value is null");
    try {
        auto id = toId(attr);
        if (id == ctx->selfId) return setError(ATG_ERR_CYCLE, "self-referential attribute cycle");
        if (g->graph.isDirty(id) || !g->graph.hasValue(id)) {
            g->graph.withoutUpdate([&] { g->graph.prefetchValue(id); });
        }
        g->graph.recordDynamicRead(ctx->selfId, id);
        const auto& stored = g->graph.stored(atg::Attribute<CValue>{id});
        type->copyInit(out_value, stored.ptr);
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_eval_poll(
    atg_eval_ctx_t* ctx,
    atg_attr_id_t attr,
    atg_type_id_t expected_type,
    void* out_value,
    bool* out_ready) {
    if (!ctx || !ctx->owner || !out_ready) return setError(ATG_ERR_INVALID_ARG, "null argument");
    if (attr == ATG_ATTR_NIL) return setError(ATG_ERR_INVALID_HANDLE, "nil attribute");
    auto* g = ctx->owner;
    auto it = g->attrTypes.find(attr);
    if (it == g->attrTypes.end() || !g->graph.contains(toId(attr)))
        return setError(ATG_ERR_INVALID_HANDLE, "invalid or dead attribute");
    if (it->second != expected_type)
        return setError(ATG_ERR_TYPE_MISMATCH, "expected_type mismatch");
    auto type = g->findType(expected_type);
    if (!type) return setError(ATG_ERR_TYPE_MISMATCH, "unknown type");
    if (type->size > 0 && !out_value)
        return setError(ATG_ERR_INVALID_ARG, "out_value is null");
    try {
        auto pit = ctx->polled.find(attr);
        if (pit == ctx->polled.end()) {
            *out_ready = false;
            return ATG_OK;
        }
        type->copyInit(out_value, pit->second.ptr);
        *out_ready = true;
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_eval_set_output(atg_eval_ctx_t* ctx, const void* value) {
    if (!ctx || !ctx->outputType) return setError(ATG_ERR_INVALID_ARG, "eval ctx is null");
    if (ctx->outputType->size > 0 && !value)
        return setError(ATG_ERR_INVALID_ARG, "value is null");
    try {
        ctx->output.emplace(ctx->outputType, ctx->outputMode, value);
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

/* =========================================================================
 * Block 2 Implementation (ABI 1.1)
 * ========================================================================= */

static atg::CounterQueryType toCounterQuery(atg_counter_query_t q) noexcept {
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

atg_status_t atg_attr_create_indirect(
    atg_graph_t* graph,
    atg_subgraph_id_t subgraph,
    atg_attr_id_t source,
    size_t logical_size,
    atg_attr_id_t* out_attr) {
    (void)logical_size;
    if (!graph || !out_attr) return setError(ATG_ERR_INVALID_ARG, "null argument");
    if (graph->graph.isInvalidated()) return setError(ATG_ERR_GRAPH_INVALIDATED, "graph is invalidated");
    auto it = graph->attrTypes.find(source);
    if (it == graph->attrTypes.end() || !graph->graph.contains(toId(source)))
        return setError(ATG_ERR_INVALID_HANDLE, "invalid source attribute");
    try {
        auto attr = graph->graph.indirect<CValue>(toId(subgraph), atg::Attribute<CValue>{toId(source)});
        graph->attrTypes[attr.id.raw()] = it->second;
        graph->attrModes[attr.id.raw()] = graph->attrModes[source];
        *out_attr = attr.id.raw();
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_indirect_get_source(const atg_graph_t* graph, atg_attr_id_t indirect, atg_attr_id_t* out_source) {
    if (!graph || !out_source) return setError(ATG_ERR_INVALID_ARG, "null argument");
    if (!graph->graph.contains(toId(indirect))) return setError(ATG_ERR_INVALID_HANDLE, "invalid indirect");
    try {
        *out_source = graph->graph.source(toId(indirect)).raw();
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_indirect_set_source(atg_graph_t* graph, atg_attr_id_t indirect, atg_attr_id_t new_source) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    if (graph->graph.isInvalidated()) return setError(ATG_ERR_GRAPH_INVALIDATED, "graph is invalidated");
    auto itInd = graph->attrTypes.find(indirect);
    auto itSrc = graph->attrTypes.find(new_source);
    if (itInd == graph->attrTypes.end() || itSrc == graph->attrTypes.end())
        return setError(ATG_ERR_INVALID_HANDLE, "invalid attribute");
    if (itInd->second != itSrc->second)
        return setError(ATG_ERR_TYPE_MISMATCH, "indirect source type mismatch");
    try {
        graph->graph.setSource(toId(indirect), toId(new_source));
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_indirect_reset_source(atg_graph_t* graph, atg_attr_id_t indirect) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    if (graph->graph.isInvalidated()) return setError(ATG_ERR_GRAPH_INVALIDATED, "graph is invalidated");
    try {
        graph->graph.resetSource(toId(indirect));
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_indirect_get_dependency(const atg_graph_t* graph, atg_attr_id_t indirect, atg_attr_id_t* out_dep) {
    if (!graph || !out_dep) return setError(ATG_ERR_INVALID_ARG, "null argument");
    if (!graph->graph.contains(toId(indirect))) return setError(ATG_ERR_INVALID_HANDLE, "invalid indirect");
    try {
        *out_dep = graph->graph.dependency(toId(indirect)).raw();
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_indirect_set_dependency(atg_graph_t* graph, atg_attr_id_t indirect, atg_attr_id_t dep) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    if (graph->graph.isInvalidated()) return setError(ATG_ERR_GRAPH_INVALIDATED, "graph is invalidated");
    try {
        graph->graph.setDependency(toId(indirect), toId(dep));
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_attr_create_offset(
    atg_graph_t* graph,
    atg_subgraph_id_t subgraph,
    atg_attr_id_t source,
    atg_type_id_t field_type,
    size_t byte_offset,
    atg_compare_mode_t compare_mode,
    atg_attr_id_t* out_attr) {
    if (!graph || !out_attr) return setError(ATG_ERR_INVALID_ARG, "null argument");
    if (graph->graph.isInvalidated()) return setError(ATG_ERR_GRAPH_INVALIDATED, "graph is invalidated");
    auto itSrc = graph->attrTypes.find(source);
    if (itSrc == graph->attrTypes.end() || !graph->graph.contains(toId(source)))
        return setError(ATG_ERR_INVALID_HANDLE, "invalid source attribute");
    auto srcType = graph->findType(itSrc->second);
    auto fldType = graph->findType(field_type);
    if (!srcType || !fldType) return setError(ATG_ERR_TYPE_MISMATCH, "unknown type");
    if (!srcType->isPOD() || !fldType->isPOD())
        return setError(ATG_ERR_TYPE_MISMATCH, "offset requires POD source and field types");
    if (byte_offset > srcType->size || fldType->size > srcType->size - byte_offset)
        return setError(ATG_ERR_OUT_OF_RANGE, "offset range exceeds source layout");
    try {
        atg::Layout valLayout{fldType->size, fldType->align};
        auto id = graph->graph.createCustomOffset(
            toId(subgraph),
            toId(source),
            std::type_index(typeid(CValue)),
            valLayout,
            [fldType, byte_offset, compare_mode](const std::any& srcAny) -> std::any {
                const auto& parentVal = std::any_cast<const CValue&>(srcAny);
                const auto* fieldPtr = static_cast<const std::byte*>(parentVal.ptr) + byte_offset;
                return CValue(fldType, compare_mode, fieldPtr);
            },
            [](const std::any& a, const std::any& b) {
                return std::any_cast<const CValue&>(a) == std::any_cast<const CValue&>(b);
            });
        graph->attrTypes[id.raw()] = field_type;
        graph->attrModes[id.raw()] = compare_mode;
        graph->readOnlyAttrs.insert(id.raw());
        *out_attr = id.raw();
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_weak_create(const atg_graph_t* graph, atg_attr_id_t attr, atg_weak_attr_id_t* out_weak) {
    if (!graph || !out_weak) return setError(ATG_ERR_INVALID_ARG, "null argument");
    *out_weak = (attr != ATG_ATTR_NIL && graph->graph.contains(toId(attr))) ? attr : ATG_WEAK_ATTR_NIL;
    return ATG_OK;
}

atg_status_t atg_weak_resolve(const atg_graph_t* graph, atg_weak_attr_id_t weak, atg_attr_id_t* out_attr) {
    if (!graph || !out_attr) return setError(ATG_ERR_INVALID_ARG, "null argument");
    *out_attr = (weak != ATG_WEAK_ATTR_NIL && graph->graph.contains(toId(weak))) ? weak : ATG_ATTR_NIL;
    return ATG_OK;
}

atg_status_t atg_weak_get_value(
    atg_graph_t* graph,
    atg_weak_attr_id_t weak,
    atg_type_id_t expected_type,
    void* out_value,
    bool* out_has_value) {
    if (!graph || !out_has_value) return setError(ATG_ERR_INVALID_ARG, "null argument");
    if (weak == ATG_WEAK_ATTR_NIL || !graph->graph.contains(toId(weak)) || !graph->graph.hasLiveTerminal(toId(weak))) {
        *out_has_value = false;
        return ATG_OK;
    }
    auto status = atg_attr_get_value(graph, weak, expected_type, out_value);
    if (status == ATG_OK) *out_has_value = true;
    else *out_has_value = false;
    return status;
}

atg_status_t atg_context_create_shared(atg_graph_t* graph, atg_context_t** out_ctx) {
    if (!graph || !out_ctx) return setError(ATG_ERR_INVALID_ARG, "null argument");
    if (graph->graph.isInvalidated()) return setError(ATG_ERR_GRAPH_INVALIDATED, "graph is invalidated");
    try {
        auto shared = graph->graph.makeSharedContext();
        *out_ctx = new atg_context{graph, std::move(shared)};
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

void atg_context_destroy(atg_context_t* ctx) {
    delete ctx;
}

atg_status_t atg_context_invalidate(atg_context_t* ctx) {
    if (!ctx || !ctx->ctx) return setError(ATG_ERR_INVALID_ARG, "ctx is null");
    try {
        ctx->ctx->invalidate();
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_context_create_subgraph(atg_context_t* ctx, atg_subgraph_id_t parent, atg_subgraph_id_t* out_subgraph) {
    if (!ctx || !ctx->ctx || !out_subgraph) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        *out_subgraph = ctx->ctx->makeSubgraph(toId(parent)).raw();
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_context_set_update_callback(
    atg_context_t* ctx, atg_callback_fn cb, void* user_ctx, atg_destroy_ctx_fn destroy_ctx) {
    if (!ctx || !ctx->ctx) return setError(ATG_ERR_INVALID_ARG, "ctx is null");
    try {
        if (!cb) {
            if (destroy_ctx && user_ctx) destroy_ctx(user_ctx);
            ctx->ctx->setUpdateCallback({});
            return ATG_OK;
        }
        auto holder = std::make_shared<RuleCtxHolder>();
        holder->ctx = user_ctx;
        holder->destroy = destroy_ctx;
        ctx->ctx->setUpdateCallback([cb, holder] { cb(holder->ctx); });
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_context_set_invalidation_callback(
    atg_context_t* ctx, atg_attr_callback_fn cb, void* user_ctx, atg_destroy_ctx_fn destroy_ctx) {
    if (!ctx || !ctx->ctx) return setError(ATG_ERR_INVALID_ARG, "ctx is null");
    try {
        if (!cb) {
            if (destroy_ctx && user_ctx) destroy_ctx(user_ctx);
            ctx->ctx->setInvalidationCallback({});
            return ATG_OK;
        }
        auto holder = std::make_shared<RuleCtxHolder>();
        holder->ctx = user_ctx;
        holder->destroy = destroy_ctx;
        ctx->ctx->setInvalidationCallback([cb, holder](atg::Id attrId) { cb(attrId.raw(), holder->ctx); });
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_context_set_needs_update(atg_context_t* ctx) {
    if (!ctx || !ctx->ctx) return setError(ATG_ERR_INVALID_ARG, "ctx is null");
    try {
        ctx->ctx->setNeedsUpdate();
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_graph_set_needs_update(atg_graph_t* graph) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    try {
        graph->graph.setNeedsUpdate();
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_graph_get_counter(const atg_graph_t* graph, atg_counter_query_t query, uint64_t* out_value) {
    if (!graph || !out_value) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        *out_value = graph->graph.counter(toCounterQuery(query));
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_context_get_counter(const atg_context_t* ctx, atg_counter_query_t query, uint64_t* out_value) {
    if (!ctx || !ctx->ctx || !out_value) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        *out_value = ctx->ctx->counter(toCounterQuery(query));
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_subgraph_add_observer(
    atg_graph_t* graph,
    atg_subgraph_id_t subgraph,
    atg_callback_fn cb,
    void* user_ctx,
    atg_destroy_ctx_fn destroy_ctx,
    atg_unique_id_t* out_token) {
    if (!graph || !cb || !out_token) return setError(ATG_ERR_INVALID_ARG, "null argument");
    if (graph->graph.isInvalidated()) return setError(ATG_ERR_GRAPH_INVALIDATED, "graph is invalidated");
    try {
        auto holder = std::make_shared<RuleCtxHolder>();
        holder->ctx = user_ctx;
        holder->destroy = destroy_ctx;
        *out_token = graph->graph.onInvalidate(toId(subgraph), [cb, holder] { cb(holder->ctx); });
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_subgraph_remove_observer(atg_graph_t* graph, atg_subgraph_id_t subgraph, atg_unique_id_t token) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    try {
        graph->graph.removeObserver(toId(subgraph), token);
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_graph_begin_deferring_invalidation(atg_graph_t* graph, bool* out_was_deferring) {
    if (!graph || !out_was_deferring) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        *out_was_deferring = graph->graph.beginDeferringInvalidation();
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_graph_end_deferring_invalidation(atg_graph_t* graph, bool was_deferring) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    try {
        graph->graph.endDeferringInvalidation(was_deferring);
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_subgraph_is_ancestor(
    const atg_graph_t* graph, atg_subgraph_id_t ancestor, atg_subgraph_id_t descendant, bool* out_result) {
    if (!graph || !out_result) return setError(ATG_ERR_INVALID_ARG, "null argument");
    *out_result = graph->graph.isAncestor(toId(ancestor), toId(descendant));
    return ATG_OK;
}

atg_status_t atg_subgraph_parent_count(const atg_graph_t* graph, atg_subgraph_id_t subgraph, size_t* out_count) {
    if (!graph || !out_count) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        *out_count = graph->graph.parentCount(toId(subgraph));
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_subgraph_get_parent(
    const atg_graph_t* graph, atg_subgraph_id_t subgraph, size_t index, atg_subgraph_id_t* out_parent) {
    if (!graph || !out_parent) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        *out_parent = graph->graph.parent(toId(subgraph), index).raw();
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_subgraph_child_count(const atg_graph_t* graph, atg_subgraph_id_t subgraph, size_t* out_count) {
    if (!graph || !out_count) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        *out_count = graph->graph.childCount(toId(subgraph));
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_subgraph_get_child(
    const atg_graph_t* graph, atg_subgraph_id_t subgraph, size_t index, atg_subgraph_id_t* out_child, uint8_t* out_tag) {
    if (!graph || !out_child) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        *out_child = graph->graph.child(toId(subgraph), index, out_tag).raw();
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_subgraph_intersects(
    const atg_graph_t* graph, atg_subgraph_id_t subgraph, uint8_t flags, bool* out_result) {
    if (!graph || !out_result) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        *out_result = graph->graph.intersects(toId(subgraph), flags);
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_subgraph_is_dirty(
    const atg_graph_t* graph, atg_subgraph_id_t subgraph, uint8_t flags, bool* out_result) {
    if (!graph || !out_result) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        *out_result = graph->graph.isDirtySubgraph(toId(subgraph), flags);
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_subgraph_update(atg_graph_t* graph, atg_subgraph_id_t subgraph, uint8_t flags) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    if (graph->graph.isInvalidated()) return setError(ATG_ERR_GRAPH_INVALIDATED, "graph is invalidated");
    try {
        graph->graph.updateSubgraph(toId(subgraph), flags);
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_attr_get_flags(const atg_graph_t* graph, atg_attr_id_t attr, uint8_t* out_flags) {
    if (!graph || !out_flags) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        *out_flags = graph->graph.flags(toId(attr));
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_attr_set_flags(atg_graph_t* graph, atg_attr_id_t attr, uint8_t flags) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    try {
        graph->graph.setFlags(toId(attr), flags);
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_attr_has_value(const atg_graph_t* graph, atg_attr_id_t attr, bool* out_has_value) {
    if (!graph || !out_has_value) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        *out_has_value = graph->graph.hasValue(toId(attr));
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_attr_get_value_state(const atg_graph_t* graph, atg_attr_id_t attr, uint8_t* out_state) {
    if (!graph || !out_state) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        *out_state = static_cast<uint8_t>(graph->graph.valueState(toId(attr)));
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_attr_invalidate_value(atg_graph_t* graph, atg_attr_id_t attr) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    try {
        graph->graph.invalidateValue(toId(attr));
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_graph_invalidate_all_values(atg_graph_t* graph) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    try {
        graph->graph.invalidateAllValues();
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_attr_validate(const atg_graph_t* graph, atg_attr_id_t attr) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    try {
        graph->graph.validate(toId(attr));
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

/* =========================================================================
 * Block 3 Implementation (ABI 1.2)
 * ========================================================================= */

static atg_string_t makeOwnedString(const std::string& s) {
    char* buf = static_cast<char*>(std::malloc(s.size() + 1));
    if (!buf) throw std::bad_alloc();
    std::memcpy(buf, s.data(), s.size());
    buf[s.size()] = '\0';
    return atg_string_t{buf, s.size()};
}

void atg_string_free(atg_string_t str) {
    std::free(str.data);
}

static atg_trace_event_kind_t toCTraceKind(atg::TraceEventKind k) noexcept {
    switch (k) {
    case atg::TraceEventKind::beginUpdate: return ATG_TRACE_BEGIN_UPDATE;
    case atg::TraceEventKind::endUpdate: return ATG_TRACE_END_UPDATE;
    case atg::TraceEventKind::updateAttribute: return ATG_TRACE_UPDATE_ATTRIBUTE;
    case atg::TraceEventKind::setValue: return ATG_TRACE_SET_VALUE;
    case atg::TraceEventKind::markDirty: return ATG_TRACE_MARK_DIRTY;
    case atg::TraceEventKind::addEdge: return ATG_TRACE_ADD_EDGE;
    case atg::TraceEventKind::removeEdge: return ATG_TRACE_REMOVE_EDGE;
    case atg::TraceEventKind::setSource: return ATG_TRACE_SET_SOURCE;
    case atg::TraceEventKind::setDependency: return ATG_TRACE_SET_DEPENDENCY;
    case atg::TraceEventKind::mutateBody: return ATG_TRACE_MUTATE_BODY;
    case atg::TraceEventKind::createSubgraph: return ATG_TRACE_CREATE_SUBGRAPH;
    case atg::TraceEventKind::invalidateSubgraph: return ATG_TRACE_INVALIDATE_SUBGRAPH;
    case atg::TraceEventKind::addChild: return ATG_TRACE_ADD_CHILD;
    case atg::TraceEventKind::removeChild: return ATG_TRACE_REMOVE_CHILD;
    case atg::TraceEventKind::setNeedsUpdate: return ATG_TRACE_SET_NEEDS_UPDATE;
    case atg::TraceEventKind::setDeadline: return ATG_TRACE_SET_DEADLINE;
    case atg::TraceEventKind::passedDeadline: return ATG_TRACE_PASSED_DEADLINE;
    case atg::TraceEventKind::namedEvent: return ATG_TRACE_NAMED_EVENT;
    case atg::TraceEventKind::beginUpdateAttribute: return ATG_TRACE_BEGIN_UPDATE_ATTRIBUTE;
    case atg::TraceEventKind::beginUpdateSubgraph: return ATG_TRACE_BEGIN_UPDATE_SUBGRAPH;
    }
    return ATG_TRACE_NAMED_EVENT;
}

atg_status_t atg_trace_add(
    atg_graph_t* graph,
    atg_trace_cb_fn cb,
    void* user_ctx,
    atg_destroy_ctx_fn destroy_ctx,
    atg_trace_mask_t mask,
    atg_unique_id_t* out_token) {
    if (!graph || !cb || !out_token) return setError(ATG_ERR_INVALID_ARG, "null argument");
    if (graph->graph.isInvalidated()) return setError(ATG_ERR_GRAPH_INVALIDATED, "graph is invalidated");
    try {
        auto holder = std::make_shared<RuleCtxHolder>();
        holder->ctx = user_ctx;
        holder->destroy = destroy_ctx;
        *out_token = graph->graph.addTrace(
            [cb, holder](const atg::TraceEvent& ev) {
                atg_trace_event_t cev{};
                cev.timestamp_ns = ev.timestampNs;
                cev.kind = toCTraceKind(ev.kind);
                cev.graph_id = ev.graphID;
                cev.primary = ev.primary.raw();
                cev.secondary = ev.secondary.raw();
                cev.changed = ev.changed;
                cev.name = ev.name.c_str();
                cb(&cev, holder->ctx);
            },
            mask);
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_trace_remove(atg_graph_t* graph, atg_unique_id_t token) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    try {
        graph->graph.removeTrace(token);
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_trace_prepare(atg_graph_t* graph, atg_unique_id_t token) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    try {
        graph->graph.prepareTrace(token);
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_trace_register_named_event(
    const char* subsystem, const char* name, atg_named_event_id_t* out_event_id) {
    if (!subsystem || !name || !out_event_id) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        *out_event_id = atg::Graph::registerNamedEvent(subsystem, name);
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_trace_record_named_event(
    atg_graph_t* graph, atg_named_event_id_t event_id, uint64_t subject) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    try {
        graph->graph.recordNamedEvent(event_id, toId(subject));
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_trace_record_custom_event(
    atg_graph_t* graph, const char* name, uint64_t subject) {
    if (!graph || !name) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        graph->graph.recordNamedEvent(std::string(name), toId(subject));
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_profile_start(atg_graph_t* graph) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    graph->graph.startProfiling();
    return ATG_OK;
}

atg_status_t atg_profile_stop(atg_graph_t* graph) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    graph->graph.stopProfiling();
    return ATG_OK;
}

atg_status_t atg_profile_is_enabled(const atg_graph_t* graph, bool* out_enabled) {
    if (!graph || !out_enabled) return setError(ATG_ERR_INVALID_ARG, "null argument");
    *out_enabled = graph->graph.isProfilingEnabled();
    return ATG_OK;
}

atg_status_t atg_profile_reset(atg_graph_t* graph) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    graph->graph.resetProfile();
    return ATG_OK;
}

void atg_profile_start_global(void) { atg::Graph::startGlobalProfiling(); }
void atg_profile_stop_global(void) { atg::Graph::stopGlobalProfiling(); }
bool atg_profile_is_global_enabled(void) { return atg::Graph::isGlobalProfilingEnabled(); }
void atg_profile_reset_global(void) { atg::Graph::resetGlobalProfile(); }

atg_status_t atg_profile_mark(atg_graph_t* graph, const char* label) {
    if (!graph || !label) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        graph->graph.markProfile(label);
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_profile_get_counts(const atg_graph_t* graph, size_t* out_attr_count, size_t* out_mark_count) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    try {
        auto snap = graph->graph.profileSnapshot();
        if (out_attr_count) *out_attr_count = snap.attributes.size();
        if (out_mark_count) *out_mark_count = snap.marks.size();
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_graph_set_should_record_tree(atg_graph_t* graph, bool enabled) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    graph->graph.setShouldRecordTree(enabled);
    return ATG_OK;
}

atg_status_t atg_graph_should_record_tree(const atg_graph_t* graph, bool* out_enabled) {
    if (!graph || !out_enabled) return setError(ATG_ERR_INVALID_ARG, "null argument");
    *out_enabled = graph->graph.shouldRecordTree();
    return ATG_OK;
}

atg_status_t atg_tree_begin_element(
    atg_graph_t* graph,
    atg_subgraph_id_t subgraph,
    atg_attr_id_t value_attr,
    const char* type_name,
    uint32_t flags,
    atg_tree_elem_id_t* out_elem) {
    if (!graph || !out_elem) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        *out_elem = graph->graph.beginTreeElement(
            toId(subgraph), toId(value_attr), type_name ? type_name : "", flags);
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_tree_end_element(atg_graph_t* graph, atg_subgraph_id_t subgraph) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    try {
        graph->graph.endTreeElement(toId(subgraph));
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_tree_add_value(
    atg_graph_t* graph,
    atg_subgraph_id_t subgraph,
    const char* key,
    atg_attr_id_t attr,
    const char* type_name,
    uint32_t flags) {
    if (!graph || !key) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        graph->graph.addTreeValue(
            toId(subgraph), key, toId(attr), type_name ? type_name : "", flags);
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_tree_get_root(const atg_graph_t* graph, atg_subgraph_id_t subgraph, atg_tree_elem_id_t* out_elem) {
    if (!graph || !out_elem) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        *out_elem = graph->graph.treeRoot(toId(subgraph));
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_graph_copy_description(
    const atg_graph_t* graph, atg_description_format_t format, atg_string_t* out_str) {
    if (!graph || !out_str) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        std::string text;
        switch (format) {
        case ATG_DESC_TEXT: text = graph->graph.description(); break;
        case ATG_DESC_DOT: text = graph->graph.dotDescription(); break;
        case ATG_DESC_JSON: text = graph->graph.jsonDescription(); break;
        default: return setError(ATG_ERR_INVALID_ARG, "unknown description format");
        }
        *out_str = makeOwnedString(text);
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_graph_archive_json(const atg_graph_t* graph, const char* path) {
    if (!graph || !path) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        if (!graph->graph.archiveJSON(path))
            return setError(ATG_ERR_INTERNAL, "failed to write JSON archive");
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_graph_search(
    const atg_graph_t* graph,
    atg_subgraph_id_t subgraph_filter,
    uint8_t flags_mask,
    bool only_dirty,
    bool only_with_value,
    atg_attr_id_t* out_attrs,
    size_t capacity,
    size_t* out_total_count) {
    if (!graph || !out_total_count) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        atg::SearchOptions opts;
        opts.subgraph = toId(subgraph_filter);
        opts.flagsMask = flags_mask;
        opts.onlyDirty = only_dirty;
        opts.onlyWithValue = only_with_value;
        auto found = graph->graph.findAttributes(opts);
        *out_total_count = found.size();
        if (out_attrs && capacity > 0) {
            size_t toCopy = found.size() < capacity ? found.size() : capacity;
            for (size_t i = 0; i < toCopy; ++i) out_attrs[i] = found[i].raw();
        }
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_debug_server_start(atg_debug_server_mode_t mode, uint16_t port, bool* out_started) {
    if (!out_started) return setError(ATG_ERR_INVALID_ARG, "out_started is null");
    auto cppMode = atg::DebugServerMode::none;
    if (mode == ATG_DEBUG_SERVER_LOCAL) cppMode = atg::DebugServerMode::local;
    else if (mode == ATG_DEBUG_SERVER_NETWORK) cppMode = atg::DebugServerMode::network;
    *out_started = atg::DebugServer::start(cppMode, port);
    return ATG_OK;
}

void atg_debug_server_stop(void) { atg::DebugServer::stop(); }
bool atg_debug_server_is_running(void) { return atg::DebugServer::isRunning(); }
uint16_t atg_debug_server_port(void) { return atg::DebugServer::port(); }

atg_status_t atg_debug_server_copy_url(atg_string_t* out_url) {
    if (!out_url) return setError(ATG_ERR_INVALID_ARG, "out_url is null");
    try {
        *out_url = makeOwnedString(atg::DebugServer::url());
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_debug_server_poll(uint32_t timeout_ms, size_t* out_handled) {
    try {
        auto n = atg::DebugServer::poll(timeout_ms);
        if (out_handled) *out_handled = n;
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

/* =========================================================================
 * Block 4 Implementation (ABI 1.3): Cancellation & Cached Attributes
 * ========================================================================= */

atg_status_t atg_eval_cancel_update(atg_eval_ctx_t* ctx) {
    if (!ctx || !ctx->owner) return setError(ATG_ERR_INVALID_ARG, "eval ctx is null");
    try {
        ctx->owner->graph.cancelUpdate();
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_eval_was_cancelled(const atg_eval_ctx_t* ctx, bool* out_cancelled) {
    if (!ctx || !ctx->owner || !out_cancelled) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        *out_cancelled = ctx->owner->graph.updateWasCancelled();
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_attr_read_cached(
    atg_graph_t* graph,
    atg_subgraph_id_t subgraph,
    uint64_t key_hash,
    const atg_rule_desc_t* desc,
    atg_attr_id_t* out_attr) {
    if (!graph || !desc || !out_attr) return setError(ATG_ERR_INVALID_ARG, "null argument");
    if (graph->graph.isInvalidated()) return setError(ATG_ERR_GRAPH_INVALIDATED, "graph is invalidated");
    if (desc->struct_size < sizeof(atg_rule_desc_t))
        return setError(ATG_ERR_INVALID_ARG, "invalid atg_rule_desc_t struct_size");
    if (!desc->eval) return setError(ATG_ERR_INVALID_ARG, "rule eval callback is null");
    auto type = graph->findType(desc->value_type);
    if (!type) return setError(ATG_ERR_TYPE_MISMATCH, "unknown value_type");
    try {
        struct CompositeKey {
            atg_type_id_t tid;
            uint64_t key;
            bool operator==(const CompositeKey&) const = default;
        };
        struct KeyHash {
            std::size_t operator()(const CompositeKey& k) const noexcept {
                return std::hash<uint64_t>{}(k.key) ^ (std::hash<uint64_t>{}(k.tid) << 1);
            }
        };
        (void)KeyHash{};
        // Encode (value_type, key_hash) into a unique uint64_t pair key via std::pair<uint64_t,uint64_t> or string.
        std::string compositeKey = std::to_string(desc->value_type) + ":" + std::to_string(key_hash);
        bool factoryCalled = false;
        auto holder = std::make_shared<RuleCtxHolder>();
        holder->ctx = desc->rule_ctx;
        holder->destroy = desc->destroy_ctx;

        atg_rule_eval_fn evalFn = desc->eval;
        atg_compare_mode_t mode = desc->compare_mode;
        atg::Layout valLayout{type->size, type->align};

        auto attr = graph->graph.cached<CValue>(
            toId(subgraph),
            compositeKey,
            [&](atg::Id ownerSg) -> atg::Attribute<CValue> {
                factoryCalled = true;
                std::optional<CValue> initial;
                if (desc->initial_value) initial.emplace(type, mode, desc->initial_value);
                return graph->graph.stateful<CValue>(
                    ownerSg,
                    [graph, type, mode, evalFn, holder](atg::Context& c) -> atg::RuleTask {
                        atg_eval_ctx ectx;
                        ectx.owner = graph;
                        ectx.selfId = c.attribute();
                        ectx.outputType = type;
                        ectx.outputMode = mode;
                        ectx.isResumable = false;
                        evalFn(&ectx, holder->ctx);
                        if (ectx.output.has_value()) co_return std::move(*ectx.output);
                        co_return atg::keepValue;
                    },
                    std::move(initial),
                    atg::Layout{16, 8},
                    valLayout);
            });
        (void)factoryCalled;
        graph->attrTypes[attr.id.raw()] = desc->value_type;
        graph->attrModes[attr.id.raw()] = desc->compare_mode;
        *out_attr = attr.id.raw();
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_attr_read_cached_if_exists(
    atg_graph_t* graph,
    atg_subgraph_id_t subgraph,
    uint64_t key_hash,
    atg_type_id_t value_type,
    atg_attr_id_t* out_attr) {
    if (!graph || !out_attr) return setError(ATG_ERR_INVALID_ARG, "null argument");
    if (graph->graph.isInvalidated()) return setError(ATG_ERR_GRAPH_INVALIDATED, "graph is invalidated");
    try {
        std::string compositeKey = std::to_string(value_type) + ":" + std::to_string(key_hash);
        auto found = graph->graph.cachedIfExists<CValue>(toId(subgraph), compositeKey);
        *out_attr = found ? found->id.raw() : ATG_ATTR_NIL;
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

} // extern "C"
