// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  atg_c_eval.cpp
//  Created by erhusoft on 2026-12-13.

#include "c_abi/atg_c_internal.h"
#include "rules/context.h"

atg::RuleTask atg_c_abi::RuleFunction::operator()(atg::Context& context) const {
    atg_eval_ctx evaluation;
    evaluation.owner = record->graph;
    evaluation.selfId = context.attribute();
    evaluation.outputType = record->type;
    evaluation.outputMode = record->mode;
    evaluation.isResumable = record->resume != nullptr;
    evaluation.context = &context;
    if (record->eval) record->eval(&evaluation, record->ctx);
    while (evaluation.isResumable) {
        const atg_rule_step_t step = record->resume(&evaluation, record->ctx);
        if (step.kind == ATG_RULE_STEP_FINISHED) break;
        if (step.kind != ATG_RULE_STEP_NEEDS_INPUT || step.input == ATG_ATTR_NIL)
            throw std::invalid_argument("Invalid resumable rule step");
        auto value = co_await context.read(atg::Attribute<CValue>{toId(step.input)});
        evaluation.polled.insert_or_assign(step.input, std::move(value));
    }
    // What it gave is there already.
    co_return atg::keepValue;
}

std::any atg_c_abi::initialValue(const atg::Graph& graph, atg::Id id) {
    const auto* rule = graph.ruleFunction<RuleFunction>(id);
    if (!rule || !rule->record->initialValue) return {};
    const auto& record = *rule->record;
    const std::align_val_t align{record.type->align};
    auto release = [align](void* place) { ::operator delete(place, align); };
    std::unique_ptr<void, decltype(release)> place(::operator new(std::max<size_t>(record.type->size, 1), align), release);
    if (!record.initialValue(record.ctx, place.get())) return {};
    return CValue(record.type, record.mode, place.get(), CValue::Moving{});
}

namespace {
atg_attr_id_t createRule(atg_graph_t* graph, atg_subgraph_id_t subgraph, RuleFunction rule, const void* initialValue, atg::Layout body) {
    const auto type = rule.record->type;
    const auto mode = rule.record->mode;
    const auto threads = rule.threads;
    std::optional<CValue> initial;
    if (initialValue) initial.emplace(type, mode, initialValue);
    auto attribute = graph->graph.stateful<CValue>(
        toId(subgraph), std::move(rule), std::move(initial), body, layout(*type));
    declareThreads(graph->graph, attribute.id, threads);
    graph->attributes.record(attribute.id.raw(), type->id, mode);
    return attribute.id.raw();
}
}

extern "C" {

atg_status_t atg_attr_create_rule(
    atg_graph_t* graph,
    atg_subgraph_id_t subgraph,
    const atg_rule_desc_t* desc,
    atg_attr_id_t* out_attr) {
    if (!graph || !desc || !out_attr) return setError(ATG_ERR_INVALID_ARG, "null argument");
    if (!isDescriptor<atg_rule_desc_t>(desc->struct_size))
        return setError(ATG_ERR_INVALID_ARG, "invalid atg_rule_desc_t struct_size");
    if (!desc->eval) return setError(ATG_ERR_INVALID_ARG, "rule eval callback is null");
    auto type = graph->findType(desc->value_type);
    if (!type) return setError(ATG_ERR_TYPE_MISMATCH, "unknown value_type");
    try {
        RuleFunction rule(graph, type, *desc);
        rule.record->eval = desc->eval;
        *out_attr = createRule(graph, subgraph, std::move(rule), desc->initial_value, bodyLayout(*desc));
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
    if (!isDescriptor<atg_resumable_rule_desc_t>(desc->struct_size))
        return setError(ATG_ERR_INVALID_ARG, "invalid atg_resumable_rule_desc_t struct_size");
    if (!desc->resume) return setError(ATG_ERR_INVALID_ARG, "resumable callback is null");
    auto type = graph->findType(desc->value_type);
    if (!type) return setError(ATG_ERR_TYPE_MISMATCH, "unknown value_type");
    try {
        RuleFunction rule(graph, type, *desc);
        rule.record->resume = desc->resume;
        *out_attr = createRule(graph, subgraph, std::move(rule), desc->initial_value, bodyLayout(*desc));
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

namespace {
/// Brings an attribute up to date and records that `reader` read it.
/// - Parameter out: Receives the stored value, which stays where it is until the graph is used again.
atg_status_t readStoredFor(
    atg_graph_t* g, atg::Id reader, atg_attr_id_t attr, atg_type_id_t expected_type, const CValue** out,
    bool prefetches = true) {
    if (attr == ATG_ATTR_NIL) return setError(ATG_ERR_INVALID_HANDLE, "nil attribute");
    const auto id = toId(attr);
    if (!g->graph.contains(id)) return setError(ATG_ERR_INVALID_HANDLE, "invalid or dead attribute");
    try {
        const atg::Attribute<CValue> attribute{id};
        // What is stored knows its type; only what has never been evaluated has to be looked up.
        if (const auto* known = std::any_cast<CValue>(&g->graph.valueOf(id))) {
            if (!known->type || known->type->id != expected_type)
                return setError(ATG_ERR_TYPE_MISMATCH, "expected_type mismatch");
        } else {
            const auto* it = g->attributes.find(attr);
            if (!it) return setError(ATG_ERR_INVALID_HANDLE, "invalid or dead attribute");
            if (it->type != expected_type) return setError(ATG_ERR_TYPE_MISMATCH, "expected_type mismatch");
        }
        if (id == reader) return setError(ATG_ERR_CYCLE, "self-referential attribute cycle");
        g->graph.readInput(reader, id, prefetches);
        *out = &g->graph.stored(attribute);
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t readStored(
    atg_eval_ctx_t* ctx, atg_attr_id_t attr, atg_type_id_t expected_type, const CValue** out, bool prefetches = true) {
    if (!ctx || !ctx->owner) return setError(ATG_ERR_INVALID_ARG, "eval ctx is null");
    return readStoredFor(ctx->owner, ctx->selfId, attr, expected_type, out, prefetches);
}
} // namespace

atg_status_t atg_attr_get_input_value(
    atg_graph_t* graph,
    atg_attr_id_t reader,
    atg_attr_id_t input,
    atg_type_id_t expected_type,
    void* out_value,
    bool* out_changed) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    if (graph->graph.isInvalidated()) return setError(ATG_ERR_GRAPH_INVALIDATED, "graph is invalidated");
    const auto id = toId(reader);
    if (!graph->graph.contains(id)) return setError(ATG_ERR_INVALID_HANDLE, "invalid or dead reader");
    try {
        const CValue* stored = nullptr;
        const auto status = readStoredFor(graph, id, input, expected_type, &stored);
        if (status != ATG_OK) return status;
        if (stored->type->size > 0 && !out_value) return setError(ATG_ERR_INVALID_ARG, "out_value is null");
        if (out_changed) *out_changed = atg::Context(graph->graph, id).hasChanged(toId(input));
        stored->type->copyInit(out_value, stored->ptr);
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

atg_status_t atg_eval_read_unprefetched(
    atg_eval_ctx_t* ctx,
    atg_attr_id_t attr,
    atg_type_id_t expected_type,
    void* out_value) {
    const CValue* stored = nullptr;
    const auto status = readStored(ctx, attr, expected_type, &stored, false);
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
    const auto* it = g->attributes.find(attr);
    if (!it || !g->graph.contains(toId(attr)))
        return setError(ATG_ERR_INVALID_HANDLE, "invalid or dead attribute");
    if (it->type != expected_type)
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
    if (!ctx) return setError(ATG_ERR_INVALID_ARG, "eval ctx is null");
    if (!ctx->outputType) return setError(ATG_ERR_INVALID_ARG, "the rule of the attribute is not running");
    if (ctx->outputType->size > 0 && !value)
        return setError(ATG_ERR_INVALID_ARG, "value is null");
    try {
        ctx->context->give(CValue(ctx->outputType, ctx->outputMode, value));
        ctx->hasGivenOutput = true;
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_eval_move_output(atg_eval_ctx_t* ctx, void* value) {
    if (!ctx) return setError(ATG_ERR_INVALID_ARG, "eval ctx is null");
    if (!ctx->outputType) return setError(ATG_ERR_INVALID_ARG, "the rule of the attribute is not running");
    if (ctx->outputType->size > 0 && !value)
        return setError(ATG_ERR_INVALID_ARG, "value is null");
    try {
        ctx->context->give(CValue(ctx->outputType, ctx->outputMode, value, CValue::Moving{}));
        ctx->hasGivenOutput = true;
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
    return ctx->hasGivenOutput ? atg_eval_get_previous(ctx, expected_type, out_value, out_has_value) : ATG_OK;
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
    const auto* it = g->attributes.find(ctx->selfId.raw());
    if (!it || !g->graph.contains(ctx->selfId))
        return setError(ATG_ERR_INVALID_HANDLE, "invalid or dead attribute");
    if (it->type != expected_type)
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
