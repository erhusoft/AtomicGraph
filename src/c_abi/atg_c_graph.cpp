// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  atg_c_graph.cpp
//  Created by erhusoft on 2026-12-13.

#include "c_abi/atg_c_internal.h"
#include <chrono>
#include <cstring>

void atg_graph::setDeadline(int64_t deadline_ns) {
    if (deadline_ns == 0) {
        graph.deadline_.reset();
        return;
    }

    using Clock = std::chrono::steady_clock;
    const auto time = Clock::time_point{
        std::chrono::duration_cast<Clock::duration>(std::chrono::nanoseconds{deadline_ns})};
    // Reuse the scoped API's trace notifications, then keep the installed deadline.
    const auto deadline = graph.withDeadline(time, [&] { return graph.deadline_; });
    graph.deadline_ = deadline;
}

int64_t atg_graph::deadline() const {
    if (!graph.deadline_) return 0;
    return std::chrono::duration_cast<std::chrono::nanoseconds>(graph.deadline_->time_since_epoch()).count();
}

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
        (*out_graph)->graph.setInitialValues(initialValue);
        // Serialize ABI values (CValue) in descriptions as their integer bytes.
        (*out_graph)->graph.setDescriptionValueFormatter([](const std::any& value) -> std::string {
            auto record = std::any_cast<const CValue>(&value);
            if (record == nullptr || !record->type || record->type->size == 0 || record->ptr == nullptr)
                return "";
            if (record->type->size <= 8) {
                std::int64_t raw = 0;
                std::memcpy(&raw, record->ptr, record->type->size);
                return std::to_string(raw);
            }
            return "<" + std::to_string(record->type->size) + " bytes>";
        });
        gLastError.clear();
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    } catch (...) {
        return setError(ATG_ERR_INTERNAL, "unknown error");
    }
}

void atg_graph_destroy(atg_graph_t* graph) {
    if (!graph) return;
    // Those who observe its subgraphs are told, as when it is invalidated.
    try {
        graph->graph.invalidate();
    } catch (...) {
        // It goes all the same.
    }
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
    // The version before `equal_in_mode` is as good.
    if (desc->struct_size < offsetof(atg_type_desc_t, equal_in_mode))
        return setError(ATG_ERR_INVALID_ARG, "invalid atg_type_desc_t struct_size");
    if (desc->align == 0 || (desc->align & (desc->align - 1)) != 0)
        return setError(ATG_ERR_INVALID_ARG, "align must be a non-zero power of two");
    if (desc->align > UINT32_MAX) return setError(ATG_ERR_INVALID_ARG, "align is too large");
    const bool pod = (desc->flags & ATG_TYPE_FLAG_POD) != 0;
    if (!pod && desc->size > 0 && (!desc->copy_init || !desc->destroy))
        return setError(ATG_ERR_INVALID_ARG, "non-POD type requires copy_init and destroy");
    try {
        auto rec = std::make_unique<TypeRecord>();
        rec->id = static_cast<atg_type_id_t>(graph->types.size() + 1);
        rec->size = desc->size;
        rec->align = static_cast<std::uint32_t>(desc->align);
        rec->flags = desc->flags & ~static_cast<std::uint32_t>(
            ATG_TYPE_FLAG_LAYOUT_PENDING | ATG_TYPE_FLAG_PUBLISH_AFTER_FIRST_COMPARE);
        if (desc->flags & ATG_TYPE_FLAG_PUBLISH_AFTER_FIRST_COMPARE)
            rec->coldModes.store(0xFF, std::memory_order_release);
        rec->layoutPending.store((desc->flags & ATG_TYPE_FLAG_LAYOUT_PENDING) != 0, std::memory_order_release);
        rec->name = desc->name ? desc->name : "";
        rec->copy_init = desc->copy_init;
        rec->destroy = desc->destroy;
        rec->equal = desc->equal;
        rec->type_ctx = desc->type_ctx;
        rec->destroy_ctx = desc->destroy_ctx;
        rec->move_init = desc->move_init;
        if (desc->struct_size >= offsetof(atg_type_desc_t, equal_in_range)) rec->equal_in_mode = desc->equal_in_mode;
        if (desc->struct_size >= sizeof(atg_type_desc_t)) rec->equal_in_range = desc->equal_in_range;
        graph->types.push_back(std::move(rec));
        *out_type = static_cast<atg_type_id_t>(graph->types.size());
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_type_set_ready(atg_graph_t* graph, atg_type_id_t type) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "null graph");
    if (type == ATG_TYPE_NIL || type > graph->types.size()) return setError(ATG_ERR_INVALID_ARG, "unknown type");
    graph->types[type - 1]->layoutPending.store(false, std::memory_order_release);
    graph->types[type - 1]->coldModes.store(0, std::memory_order_release);
    return ATG_OK;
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

atg_status_t atg_graph_get_context(atg_graph_t* graph, atg_context_t** out_ctx) {
    if (!graph || !out_ctx) return setError(ATG_ERR_INVALID_ARG, "null argument");
    if (graph->graph.isInvalidated()) return setError(ATG_ERR_GRAPH_INVALIDATED, "graph is invalidated");
    try {
        *out_ctx = new atg_context{graph, graph->graph.defaultContext().shared_from_this()};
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

atg_status_t atg_graph_invalidate_all_values(atg_graph_t* graph) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    try {
        graph->graph.invalidateAllValues();
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_graph_clear_update(atg_graph_t* graph, atg_update_token_t* out_token) {
    if (!graph || !out_token) return setError(ATG_ERR_INVALID_ARG, "null argument");
    auto tok = graph->graph.clearUpdate();
    out_token->updating = tok.updating;
    out_token->evaluating = tok.evaluating.raw();
    return ATG_OK;
}

atg_status_t atg_graph_set_update(atg_graph_t* graph, atg_update_token_t token) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    atg::Graph::UpdateToken tok;
    tok.updating = token.updating;
    tok.evaluating = toId(token.evaluating);
    graph->graph.setUpdate(tok);
    return ATG_OK;
}

atg_status_t atg_graph_set_deadline(atg_graph_t* graph, int64_t deadline_ns) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    try {
        graph->setDeadline(deadline_ns);
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_graph_get_deadline(const atg_graph_t* graph, int64_t* out_ns) {
    if (!graph || !out_ns) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        *out_ns = graph->deadline();
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_graph_has_deadline_passed(atg_graph_t* graph, bool* out_passed) {
    if (!graph || !out_passed) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        *out_passed = graph->graph.hasDeadlinePassed();
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_graph_cancel_update_if_needed(atg_graph_t* graph) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    try {
        graph->graph.cancelUpdateIfNeeded();
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_graph_cancel_update(atg_graph_t* graph) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    try {
        graph->graph.cancelUpdate();
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_graph_update_was_cancelled(const atg_graph_t* graph, bool* out_cancelled) {
    if (!graph || !out_cancelled) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        *out_cancelled = graph->graph.updateWasCancelled();
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_graph_current_was_modified(const atg_graph_t* graph, bool* out_modified) {
    if (!graph || !out_modified) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        *out_modified = graph->graph.currentWasModified();
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_graph_without_update(atg_graph_t* graph, atg_callback_fn cb, void* user_ctx) {
    if (!graph || !cb) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        graph->graph.withoutUpdate([&] { cb(user_ctx); });
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_graph_with_main_thread_handler(
    atg_graph_t* graph, atg_main_thread_handler_fn handler, atg_callback_fn body, void* user_ctx) {
    if (!graph || !handler || !body) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        graph->graph.withMainThreadHandler(
            [&](const std::function<void()>& run) {
                struct Continuation {
                    const std::function<void()>& run;
                    std::exception_ptr error;
                    bool invoked = false;
                } continuation{run, {}, false};
                handler([](void* raw) {
                    auto& continuation = *static_cast<Continuation*>(raw);
                    if (std::exchange(continuation.invoked, true)) return;
                    try {
                        continuation.run();
                    } catch (...) {
                        continuation.error = std::current_exception();
                    }
                }, &continuation, user_ctx);
                if (continuation.error) std::rethrow_exception(continuation.error);
            },
            [&] { body(user_ctx); });
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_graph_breadth_first_search(
    atg_graph_t* graph, atg_attr_id_t start, uint32_t options, atg_attr_predicate_fn cb,
    void* user_ctx, bool* out_found) {
    static_assert(static_cast<uint32_t>(ATG_SEARCH_INPUTS) == atg::searchInputs);
    static_assert(static_cast<uint32_t>(ATG_SEARCH_OUTPUTS) == atg::searchOutputs);
    static_assert(static_cast<uint32_t>(ATG_SEARCH_GRAPH_CONTEXTS) == atg::traverseGraphContexts);
    if (!graph || !cb || !out_found) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        *out_found = graph->graph.breadthFirstSearch(toId(start), options, [&](atg::Id attr) {
            return cb(attr.raw(), user_ctx);
        });
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

} // extern "C"
