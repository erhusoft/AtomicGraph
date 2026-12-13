#include "c_abi/atg_c.h"
#include "rules/context.h"
#include "subgraphs/graph.h"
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

    CValue() = default;

    CValue(std::shared_ptr<TypeRecord> t, atg_compare_mode_t m, const void* src)
        : type(std::move(t)), mode(m) {
        if (type && type->size > 0) {
            ptr = ::operator new(type->size, std::align_val_t{type->align});
            try {
                type->copyInit(ptr, src);
            } catch (...) {
                ::operator delete(ptr, std::align_val_t{type->align});
                ptr = nullptr;
                throw;
            }
        }
    }

    CValue(const CValue& other) : type(other.type), mode(other.mode) {
        if (type && type->size > 0 && other.ptr) {
            ptr = ::operator new(type->size, std::align_val_t{type->align});
            try {
                type->copyInit(ptr, other.ptr);
            } catch (...) {
                ::operator delete(ptr, std::align_val_t{type->align});
                ptr = nullptr;
                throw;
            }
        }
    }

    CValue(CValue&& other) noexcept
        : type(std::move(other.type)), mode(other.mode), ptr(std::exchange(other.ptr, nullptr)) {}

    CValue& operator=(const CValue& other) {
        if (this == &other) return *this;
        CValue copy(other);
        *this = std::move(copy);
        return *this;
    }

    CValue& operator=(CValue&& other) noexcept {
        if (this == &other) return *this;
        reset();
        type = std::move(other.type);
        mode = other.mode;
        ptr = std::exchange(other.ptr, nullptr);
        return *this;
    }

    ~CValue() { reset(); }

    void reset() noexcept {
        if (ptr && type) {
            type->destroyValue(ptr);
            ::operator delete(ptr, std::align_val_t{type->align});
            ptr = nullptr;
        }
    }

    bool operator==(const CValue& other) const {
        if (!type || !other.type || type->id != other.type->id) return false;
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
    atg::Graph graph;

    std::shared_ptr<TypeRecord> findType(atg_type_id_t tid) const noexcept {
        if (tid == ATG_TYPE_NIL || tid > types.size()) return nullptr;
        return types[tid - 1];
    }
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

} // extern "C"
