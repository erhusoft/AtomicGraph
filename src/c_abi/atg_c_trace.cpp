// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  atg_c_trace.cpp
//  Created by erhusoft on 2026-12-13.

#include "c_abi/atg_c_internal.h"
#include "debug/server.h"

namespace atg_c_abi {
// Builds the engine table from the C table, binding the context into each slot.
// Identity parameters convert to their raw uint64 ABI representation.
atg::TraceTable makeNativeTable(const atg_trace_table_t& table, void* user_ctx) {
    atg::TraceTable out;
    out.version = table.version;
#define ATG_VOID(c, cpp) if (table.c) out.cpp = [user_ctx, fn = table.c] { fn(user_ctx); };
#define ATG_ID(c, cpp) \
    if (table.c) out.cpp = [user_ctx, fn = table.c](atg::Id a) { fn(user_ctx, a.raw()); };
#define ATG_ID_BOOL(c, cpp) \
    if (table.c) out.cpp = [user_ctx, fn = table.c](atg::Id a, bool b) { fn(user_ctx, a.raw(), b); };
#define ATG_ID_U64(c, cpp) \
    if (table.c) out.cpp = [user_ctx, fn = table.c](atg::Id a, std::uint64_t b) { fn(user_ctx, a.raw(), b); };
#define ATG_ID_ID(c, cpp) \
    if (table.c) out.cpp = [user_ctx, fn = table.c](atg::Id a, atg::Id b) { fn(user_ctx, a.raw(), b.raw()); };

#define ATG_ID_ID_BOOL(c, cpp) \
    if (table.c) out.cpp = [user_ctx, fn = table.c](atg::Id a, atg::Id b, bool p) { \
        fn(user_ctx, a.raw(), b.raw(), p); };
#define ATG_STR(c, cpp) \
    if (table.c) out.cpp = [user_ctx, fn = table.c](const char* n) { fn(user_ctx, n); };
#define ATG_ID_STR(c, cpp) \
    if (table.c) out.cpp = [user_ctx, fn = table.c](atg::Id a, const char* n) { fn(user_ctx, a.raw(), n); };
    ATG_VOID(begin_trace, beginTrace)
    ATG_VOID(end_trace, endTrace)
    ATG_ID_U64(begin_subgraph_update, beginSubgraphUpdate)
    ATG_ID(end_subgraph_update, endSubgraphUpdate)
    ATG_ID(begin_node_update, beginNodeUpdate)
    ATG_ID_BOOL(end_node_update, endNodeUpdate)
    ATG_ID(begin_value_update, beginValueUpdate)
    ATG_ID_BOOL(end_value_update, endValueUpdate)
    ATG_VOID(begin_graph_update, beginGraphUpdate)
    ATG_VOID(end_graph_update, endGraphUpdate)
    ATG_ID(begin_graph_invalidation, beginGraphInvalidation)
    ATG_ID(end_graph_invalidation, endGraphInvalidation)
    ATG_ID(begin_modify_node, beginModifyNode)
    ATG_ID(end_modify_node, endModifyNode)
    ATG_ID_STR(begin_event, beginEvent)
    ATG_ID_STR(end_event, endEvent)
    ATG_VOID(graph_created, graphCreated)
    ATG_VOID(graph_destroy, graphDestroy)
    ATG_VOID(graph_needs_update, graphNeedsUpdate)
    ATG_ID(subgraph_created, subgraphCreated)
    ATG_ID(subgraph_destroy, subgraphDestroy)
    ATG_ID_ID(subgraph_add_child, subgraphAddChild)
    ATG_ID_ID(subgraph_remove_child, subgraphRemoveChild)
    ATG_ID(node_added, nodeAdded)
    if (table.node_add_edge) {
        out.nodeAddEdge = [user_ctx, fn = table.node_add_edge](atg::Id a, atg::Id b, std::uint8_t c) {
            fn(user_ctx, a.raw(), b.raw(), c);
        };
    }
    ATG_ID_ID(node_remove_edge, nodeRemoveEdge)
    ATG_ID_ID_BOOL(node_set_edge_pending, nodeSetEdgePending)
    ATG_ID_BOOL(node_set_dirty, nodeSetDirty)
    ATG_ID_BOOL(node_set_pending, nodeSetPending)
    if (table.node_set_value) {
        out.nodeSetValue = [user_ctx, fn = table.node_set_value](atg::Id a, const std::any& v) {
            fn(user_ctx, a.raw(), &v);
        };
    }
    ATG_ID(node_mark_value, nodeMarkValue)
    ATG_ID(indirect_node_added, indirectNodeAdded)
    ATG_ID_ID(indirect_node_set_source, indirectNodeSetSource)
    ATG_ID_ID(indirect_node_set_dependency, indirectNodeSetDependency)
    ATG_STR(profile_mark, profileMark)
    ATG_STR(custom_event, customEvent)
    if (table.named_event) {
        out.namedEvent = [user_ctx, fn = table.named_event](atg::NamedEventId e, atg::Id a) {
            fn(user_ctx, e, a.raw());
        };
    }
    if (table.set_deadline) {
        out.setDeadline = [user_ctx, fn = table.set_deadline](std::uint64_t ns) { fn(user_ctx, ns); };
    }
    ATG_VOID(passed_deadline, passedDeadline)
    ATG_ID(compare_failed, compareFailed)
#undef ATG_VOID
#undef ATG_ID
#undef ATG_ID_BOOL
#undef ATG_ID_U64
#undef ATG_ID_ID
#undef ATG_ID_ID_U8
#undef ATG_ID_ID_BOOL
#undef ATG_STR
#undef ATG_ID_STR
    return out;
}

} // namespace atg_c_abi

extern "C" {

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
atg_status_t atg_trace_start(atg_graph_t* graph, const char* path, atg_trace_mask_t mask) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        graph->graph.startTracing(path ? std::string(path) : std::string(), static_cast<atg::TraceEventMask>(mask));
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_trace_stop(atg_graph_t* graph) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        graph->graph.stopTracing();
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_trace_sync(atg_graph_t* graph) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        graph->graph.syncTracing();
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_trace_reset(atg_graph_t* graph) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        graph->graph.resetTracing();
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_trace_is_active(atg_graph_t* graph, bool* out_active) {
    if (!graph || !out_active) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        *out_active = graph->graph.isTracingActive();
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_trace_copy_path(atg_graph_t* graph, atg_string_t* out_str) {
    if (!graph || !out_str) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        *out_str = makeOwnedString(graph->graph.tracingPath());
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_trace_event_enabled(atg_graph_t* graph, atg_trace_mask_t event_mask, bool* out_enabled) {
    if (!graph || !out_enabled) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        if (!graph->graph.isTracingActive()) {
            *out_enabled = false;
            return ATG_OK;
        }
        const auto raw = static_cast<unsigned>(event_mask);
        int kindIndex = -1;
        for (unsigned bit = 0; bit < 32; ++bit) {
            if (raw & (1u << bit)) { kindIndex = static_cast<int>(bit); break; }
        }
        if (kindIndex < 0) return setError(ATG_ERR_INVALID_ARG, "empty event mask");
        *out_enabled = graph->graph.traceEventEnabled(static_cast<atg::TraceEventKind>(kindIndex));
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
atg_status_t atg_profile_begin_event(atg_graph_t* graph, const char* label) {
    if (!graph || !label) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        graph->graph.beginProfileEvent(label);
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_profile_end_event(atg_graph_t* graph) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        graph->graph.endProfileEvent();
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

atg_status_t atg_graph_copy_dict_description(
    const atg_graph_t* graph, int include_values, atg_string_t* out_str) {
    if (!graph || !out_str) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        *out_str = makeOwnedString(graph->graph.graphDictDescription(include_values != 0));
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_graph_copy_description_ex(
    const atg_graph_t* graph, int include_values, size_t truncation_limit, atg_string_t* out_str) {
    if (!graph || !out_str) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        atg::DescriptionOptions options;
        options.includeValues = include_values != 0;
        options.truncationLimit = truncation_limit;
        *out_str = makeOwnedString(graph->graph.description(options));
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

atg_status_t atg_debug_server_poll_graph(const atg_graph_t* graph, uint32_t timeout_ms, size_t* out_handled) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    try {
        auto n = atg::DebugServer::poll(timeout_ms, &graph->graph);
        if (out_handled) *out_handled = n;
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_graph_set_trace_table(
    atg_graph_t* graph, const atg_trace_table_t* table, void* user_ctx, atg_destroy_ctx_fn destroy_ctx) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        // Replacing (or clearing) the table releases the previous holder, which invokes
        // its destroy callback exactly once.
        graph->nativeTableHolder.reset();
        if (!table) {
            graph->graph.clearTraceTable();
            return ATG_OK;
        }
        struct Holder {
            atg_destroy_ctx_fn destroy;
            void* user_ctx;
            ~Holder() {
                if (destroy && user_ctx) destroy(user_ctx);
            }
        };
        auto holder = std::make_shared<Holder>();
        holder->destroy = destroy_ctx;
        holder->user_ctx = user_ctx;
        graph->graph.setTraceTable(makeNativeTable(*table, user_ctx));
        graph->nativeTableHolder = holder;
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

} // extern "C"
