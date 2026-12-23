// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  atg_c_eval.cpp
//  Created by erhusoft on 2026-12-13.

#include "c_abi/atg_c_internal.h"
#include "rules/context.h"

extern "C" {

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
        atg::Layout valLayout{type->size, type->align, false, type->isPOD()};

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
        atg::Layout valLayout{type->size, type->align, false, type->isPOD()};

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

namespace {
/// Brings an attribute up to date and records that the rule of `ctx` read it.
/// - Parameter out: Receives the stored value, which stays where it is until the graph is used again.
atg_status_t readStored(atg_eval_ctx_t* ctx, atg_attr_id_t attr, atg_type_id_t expected_type, const CValue** out) {
    if (!ctx || !ctx->owner) return setError(ATG_ERR_INVALID_ARG, "eval ctx is null");
    if (attr == ATG_ATTR_NIL) return setError(ATG_ERR_INVALID_HANDLE, "nil attribute");
    auto* g = ctx->owner;
    const auto id = toId(attr);
    if (!g->graph.contains(id)) return setError(ATG_ERR_INVALID_HANDLE, "invalid or dead attribute");
    try {
        const atg::Attribute<CValue> attribute{id};
        const bool hasValue = g->graph.hasValue(id);
        // What is stored knows its type; only what has never been evaluated has to be looked up.
        if (hasValue) {
            const auto& type = g->graph.stored(attribute).type;
            if (!type || type->id != expected_type) return setError(ATG_ERR_TYPE_MISMATCH, "expected_type mismatch");
        } else {
            const auto it = g->attrTypes.find(attr);
            if (it == g->attrTypes.end()) return setError(ATG_ERR_INVALID_HANDLE, "invalid or dead attribute");
            if (it->second != expected_type) return setError(ATG_ERR_TYPE_MISMATCH, "expected_type mismatch");
        }
        if (id == ctx->selfId) return setError(ATG_ERR_CYCLE, "self-referential attribute cycle");
        bool nestedCancelled = false;
        if (!hasValue || g->graph.isDirty(id)) {
            g->graph.withoutUpdate([&] { nestedCancelled = g->graph.prefetchValueChecked(id); });
        }
        g->graph.recordDynamicRead(ctx->selfId, id);
        if (nestedCancelled && g->graph.isUpdating()) {
            g->graph.cancelUpdate();
        }
        *out = &g->graph.stored(attribute);
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}
} // namespace

atg_status_t atg_eval_read(
    atg_eval_ctx_t* ctx,
    atg_attr_id_t attr,
    atg_type_id_t expected_type,
    void* out_value) {
    const CValue* stored = nullptr;
    const auto status = readStored(ctx, attr, expected_type, &stored);
    if (status != ATG_OK) return status;
    if (stored->type->size > 0 && !out_value) return setError(ATG_ERR_INVALID_ARG, "out_value is null");
    try {
        stored->type->copyInit(out_value, stored->ptr);
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_eval_borrow(
    atg_eval_ctx_t* ctx,
    atg_attr_id_t attr,
    atg_type_id_t expected_type,
    const void** out_value) {
    if (!out_value) return setError(ATG_ERR_INVALID_ARG, "out_value is null");
    const CValue* stored = nullptr;
    const auto status = readStored(ctx, attr, expected_type, &stored);
    if (status != ATG_OK) return status;
    // A value without a size has no storage of its own.
    *out_value = stored->ptr ? stored->ptr : stored->inlineBuffer;
    return ATG_OK;
}

atg_status_t atg_eval_read_changed(
    atg_eval_ctx_t* ctx,
    atg_attr_id_t attr,
    atg_type_id_t expected_type,
    void* out_value,
    bool* out_changed) {
    if (!out_changed) return setError(ATG_ERR_INVALID_ARG, "out_changed is null");
    const auto status = atg_eval_read(ctx, attr, expected_type, out_value);
    if (status != ATG_OK) return status;
    try {
        *out_changed = atg::Context(ctx->owner->graph, ctx->selfId).hasChanged(toId(attr));
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_eval_any_inputs_changed(
    atg_eval_ctx_t* ctx,
    const atg_attr_id_t* excluded,
    size_t excluded_count,
    bool* out_changed) {
    if (!ctx || !ctx->owner || !out_changed || (excluded_count > 0 && !excluded))
        return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        std::vector<atg::Id> ids;
        ids.reserve(excluded_count);
        for (size_t i = 0; i < excluded_count; ++i) ids.push_back(toId(excluded[i]));
        *out_changed = atg::Context(ctx->owner->graph, ctx->selfId).anyInputsChanged(ids);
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

atg_status_t atg_eval_move_output(atg_eval_ctx_t* ctx, void* value) {
    if (!ctx || !ctx->outputType) return setError(ATG_ERR_INVALID_ARG, "eval ctx is null");
    if (ctx->outputType->size > 0 && !value)
        return setError(ATG_ERR_INVALID_ARG, "value is null");
    try {
        ctx->output.emplace(ctx->outputType, ctx->outputMode, value, CValue::Moving{});
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_eval_get_output(
    atg_eval_ctx_t* ctx,
    atg_type_id_t expected_type,
    void* out_value,
    bool* out_has_value) {
    if (!ctx || !ctx->outputType || !out_has_value) return setError(ATG_ERR_INVALID_ARG, "null argument");
    *out_has_value = false;
    if (!ctx->output) return ATG_OK;
    if (ctx->outputType->id != expected_type) return setError(ATG_ERR_TYPE_MISMATCH, "expected_type mismatch");
    if (ctx->outputType->size > 0 && !out_value) return setError(ATG_ERR_INVALID_ARG, "out_value is null");
    try {
        ctx->outputType->copyInit(out_value, ctx->output->ptr);
        *out_has_value = true;
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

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

atg_status_t atg_eval_self(const atg_eval_ctx_t* ctx, atg_attr_id_t* out_attr) {
    if (!ctx || !out_attr) return setError(ATG_ERR_INVALID_ARG, "null argument");
    *out_attr = ctx->selfId.raw();
    return ATG_OK;
}

atg_status_t atg_eval_get_previous(
    const atg_eval_ctx_t* ctx,
    atg_type_id_t expected_type,
    void* out_value,
    bool* out_has_value) {
    if (!ctx || !ctx->owner || !out_has_value) return setError(ATG_ERR_INVALID_ARG, "null argument");
    auto* g = ctx->owner;
    auto it = g->attrTypes.find(ctx->selfId.raw());
    if (it == g->attrTypes.end() || !g->graph.contains(ctx->selfId))
        return setError(ATG_ERR_INVALID_HANDLE, "invalid or dead attribute");
    if (it->second != expected_type)
        return setError(ATG_ERR_TYPE_MISMATCH, "expected_type mismatch");
    auto type = g->findType(expected_type);
    if (!type) return setError(ATG_ERR_TYPE_MISMATCH, "unknown type");
    if (type->size > 0 && !out_value)
        return setError(ATG_ERR_INVALID_ARG, "out_value is null");
    try {
        if (!g->graph.hasValue(ctx->selfId)) {
            *out_has_value = false;
            return ATG_OK;
        }
        const auto& stored = g->graph.stored(atg::Attribute<CValue>{ctx->selfId});
        type->copyInit(out_value, stored.ptr);
        *out_has_value = true;
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

} // extern "C"
