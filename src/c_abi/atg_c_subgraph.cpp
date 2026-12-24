// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  atg_c_subgraph.cpp
//  Created by erhusoft on 2026-12-13.

#include "c_abi/atg_c_internal.h"

extern "C" {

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

atg_status_t atg_subgraph_retain(atg_graph_t* graph, atg_subgraph_id_t subgraph, atg_subgraph_ref_t** out_ref) {
    if (!graph || !out_ref) return setError(ATG_ERR_INVALID_ARG, "null argument");
    *out_ref = nullptr;
    if (subgraph == ATG_SUBGRAPH_NIL) return setError(ATG_ERR_INVALID_HANDLE, "nil subgraph");
    try {
        *out_ref = reinterpret_cast<atg_subgraph_ref_t*>(graph->graph.hold(toId(subgraph)));
        if (!*out_ref) return setError(ATG_ERR_INVALID_HANDLE, "Nobody holds the subgraph any more");
        return ATG_OK;
    } catch (const std::invalid_argument& ex) {
        return setError(ATG_ERR_INVALID_HANDLE, ex.what());
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_subgraph_release(atg_subgraph_ref_t* ref) {
    if (!ref) return setError(ATG_ERR_INVALID_ARG, "ref is null");
    try {
        atg::Graph::letGo(reinterpret_cast<atg::SubgraphHold*>(ref));
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_subgraph_is_valid(const atg_graph_t* graph, atg_subgraph_id_t subgraph, bool* out_valid) {
    if (!graph || !out_valid) return setError(ATG_ERR_INVALID_ARG, "null argument");
    *out_valid = (subgraph != ATG_SUBGRAPH_NIL) && graph->graph.isValid(toId(subgraph));
    return ATG_OK;
}

atg_status_t atg_subgraph_get_context_id(
    const atg_graph_t* graph, atg_subgraph_id_t subgraph, uint64_t* out_context_id) {
    if (!graph || !out_context_id) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        *out_context_id = graph->graph.contextID(toId(subgraph));
        return ATG_OK;
    } catch (const std::invalid_argument& ex) {
        return setError(ATG_ERR_INVALID_HANDLE, ex.what());
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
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

atg_status_t atg_subgraph_for_each(
    atg_graph_t* graph,
    atg_subgraph_id_t subgraph,
    uint8_t flags,
    atg_attr_callback_fn cb,
    void* user_ctx) {
    if (!graph || !cb) return setError(ATG_ERR_INVALID_ARG, "null argument");
    if (graph->graph.isInvalidated()) return setError(ATG_ERR_GRAPH_INVALIDATED, "graph is invalidated");
    try {
        graph->graph.forEach(toId(subgraph), flags, [cb, user_ctx](atg::Id attrId) {
            cb(attrId.raw(), user_ctx);
        });
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

} // extern "C"
