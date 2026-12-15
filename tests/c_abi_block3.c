#include "atomicgraph/atg_c.h"
#include <stdalign.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#endif

#define C_CHECK(cond)                                                          \
    do {                                                                       \
        if (!(cond)) {                                                         \
            fprintf(stderr, "%s:%d: CHECK FAILED: %s (last_err=%s)\n",         \
                    __FILE__, __LINE__, #cond, atg_last_error_message());      \
            exit(EXIT_FAILURE);                                                \
        }                                                                      \
    } while (0)

typedef struct trace_stats_t {
    int total;
    int create_sg;
    int named;
    int set_value;
    char last_name[64];
    int* destroyed;
} trace_stats_t;

static void trace_cb(const atg_trace_event_t* ev, void* raw) {
    trace_stats_t* s = (trace_stats_t*)raw;
    s->total++;
    if (ev->kind == ATG_TRACE_CREATE_SUBGRAPH) s->create_sg++;
    if (ev->kind == ATG_TRACE_SET_VALUE) s->set_value++;
    if (ev->kind == ATG_TRACE_NAMED_EVENT) {
        s->named++;
        if (ev->name) {
            snprintf(s->last_name, sizeof(s->last_name), "%s", ev->name);
        }
    }
}

static void trace_stats_destroy(void* raw) {
    trace_stats_t* s = (trace_stats_t*)raw;
    if (s->destroyed) (*s->destroyed)++;
    free(s);
}

typedef struct double_rule_ctx_t {
    atg_attr_id_t src;
    atg_type_id_t type;
} double_rule_ctx_t;

static void double_int_rule(atg_eval_ctx_t* ctx, void* raw) {
    double_rule_ctx_t* c = (double_rule_ctx_t*)raw;
    int32_t v = 0;
    C_CHECK(atg_eval_read(ctx, c->src, c->type, &v) == ATG_OK);
    int32_t out = v * 2;
    C_CHECK(atg_eval_set_output(ctx, &out) == ATG_OK);
}

int main(void) {
    uint32_t maj = 0, min = 0;
    atg_abi_version(&maj, &min);
    C_CHECK(maj == 1 && min >= 2);

    atg_graph_t* g = NULL;
    C_CHECK(atg_graph_create(&g) == ATG_OK);
    atg_subgraph_id_t root = ATG_SUBGRAPH_NIL;
    C_CHECK(atg_graph_root_subgraph(g, &root) == ATG_OK);

    atg_type_desc_t i32_desc = {
        .struct_size = sizeof(atg_type_desc_t),
        .size = sizeof(int32_t), .align = alignof(int32_t),
        .flags = ATG_TYPE_FLAG_POD, .name = "int32"
    };
    atg_type_id_t i32_type = ATG_TYPE_NIL;
    C_CHECK(atg_type_register(g, &i32_desc, &i32_type) == ATG_OK);

    atg_subgraph_id_t sg = ATG_SUBGRAPH_NIL;
    C_CHECK(atg_subgraph_create(g, root, &sg) == ATG_OK);

    int32_t init = 21;
    atg_attr_id_t src = ATG_ATTR_NIL, rule = ATG_ATTR_NIL;
    C_CHECK(atg_attr_create_input(g, sg, i32_type, ATG_COMPARE_BITWISE, &init, &src) == ATG_OK);
    double_rule_ctx_t* rctx = (double_rule_ctx_t*)malloc(sizeof(double_rule_ctx_t));
    rctx->src = src; rctx->type = i32_type;
    atg_rule_desc_t rdesc = {
        .struct_size = sizeof(atg_rule_desc_t),
        .value_type = i32_type, .compare_mode = ATG_COMPARE_BITWISE,
        .eval = double_int_rule, .rule_ctx = rctx, .destroy_ctx = free
    };
    C_CHECK(atg_attr_create_rule(g, sg, &rdesc, &rule) == ATG_OK);

    /* 1. Profiling (per-graph + global + marks). */
    C_CHECK(atg_profile_start(g) == ATG_OK);
    bool prof = false;
    C_CHECK(atg_profile_is_enabled(g, &prof) == ATG_OK && prof);

    int32_t out = 0;
    C_CHECK(atg_attr_get_value(g, rule, i32_type, &out) == ATG_OK && out == 42);
    C_CHECK(atg_profile_mark(g, "frame-c11") == ATG_OK);

    size_t attr_cnt = 0, mark_cnt = 0;
    C_CHECK(atg_profile_get_counts(g, &attr_cnt, &mark_cnt) == ATG_OK);
    C_CHECK(attr_cnt >= 1 && mark_cnt == 1);
    C_CHECK(atg_profile_stop(g) == ATG_OK);
    C_CHECK(atg_profile_reset(g) == ATG_OK);
    C_CHECK(atg_profile_get_counts(g, &attr_cnt, &mark_cnt) == ATG_OK && attr_cnt == 0 && mark_cnt == 0);

    atg_profile_start_global();
    C_CHECK(atg_profile_is_global_enabled());
    atg_profile_reset_global();
    atg_profile_stop_global();
    C_CHECK(!atg_profile_is_global_enabled());

    /* 2. Tracing (mask, prepareTrace, registered named events, destroy_ctx). */
    int stats_destroyed = 0;
    trace_stats_t* stats = (trace_stats_t*)calloc(1, sizeof(trace_stats_t));
    stats->destroyed = &stats_destroyed;
    atg_unique_id_t trace_tok = 0;
    C_CHECK(atg_trace_add(g, trace_cb, stats, trace_stats_destroy, ATG_TRACE_MASK_ALL, &trace_tok) == ATG_OK);
    C_CHECK(atg_trace_prepare(g, trace_tok) == ATG_OK);
    C_CHECK(stats->create_sg >= 2);

    atg_named_event_id_t ev_id = 0;
    C_CHECK(atg_trace_register_named_event("CABI", "Tick", &ev_id) == ATG_OK && ev_id > 0);
    C_CHECK(atg_trace_record_named_event(g, ev_id, src) == ATG_OK);
    C_CHECK(stats->named == 1 && strcmp(stats->last_name, "CABI:Tick") == 0);

    C_CHECK(atg_trace_remove(g, trace_tok) == ATG_OK);
    C_CHECK(stats_destroyed == 1);

    /* 3. Tree recording. */
    C_CHECK(atg_graph_set_should_record_tree(g, true) == ATG_OK);
    bool rec_tree = false;
    C_CHECK(atg_graph_should_record_tree(g, &rec_tree) == ATG_OK && rec_tree);
    atg_tree_elem_id_t elem = 0, tree_root = 0;
    C_CHECK(atg_tree_begin_element(g, sg, rule, "CounterView", 1u, &elem) == ATG_OK && elem != 0);
    C_CHECK(atg_tree_add_value(g, sg, "count", src, "Int32", 0u) == ATG_OK);
    C_CHECK(atg_tree_end_element(g, sg) == ATG_OK);
    C_CHECK(atg_tree_get_root(g, sg, &tree_root) == ATG_OK && tree_root == elem);

    /* 4. Description (Text/DOT/JSON), Search & ArchiveJSON. */
    atg_string_t txt = {NULL, 0}, dot = {NULL, 0}, jsn = {NULL, 0};
    C_CHECK(atg_graph_copy_description(g, ATG_DESC_TEXT, &txt) == ATG_OK && txt.len > 0);
    C_CHECK(atg_graph_copy_description(g, ATG_DESC_DOT, &dot) == ATG_OK && strstr(dot.data, "digraph") != NULL);
    C_CHECK(atg_graph_copy_description(g, ATG_DESC_JSON, &jsn) == ATG_OK && strstr(jsn.data, "\"graphID\":") != NULL);
    atg_string_free(txt);
    atg_string_free(dot);
    atg_string_free(jsn);

    char json_path[512];
#ifdef _WIN32
    char tmp_dir[MAX_PATH];
    DWORD tmp_len = GetTempPathA(MAX_PATH, tmp_dir);
    C_CHECK(tmp_len > 0 && tmp_len < MAX_PATH);
    snprintf(json_path, sizeof(json_path), "%satg_c_abi_block3.json", tmp_dir);
#else
    snprintf(json_path, sizeof(json_path), "/tmp/atg_c_abi_block3.json");
#endif
    C_CHECK(atg_graph_archive_json(g, json_path) == ATG_OK);
    remove(json_path);

    atg_attr_id_t found[8];
    size_t total_found = 0;
    C_CHECK(atg_graph_search(g, sg, 0, false, true, found, 8, &total_found) == ATG_OK);
    C_CHECK(total_found == 2);

    /* 5. DebugServer TCP lifecycle through C ABI. */
    atg_debug_server_stop();
    bool started = false;
    C_CHECK(atg_debug_server_start(ATG_DEBUG_SERVER_LOCAL, 0, &started) == ATG_OK && started);
    C_CHECK(atg_debug_server_is_running());
    C_CHECK(atg_debug_server_port() > 0);
    atg_string_t url = {NULL, 0};
    C_CHECK(atg_debug_server_copy_url(&url) == ATG_OK && strstr(url.data, "ag://127.0.0.1:") != NULL);
    atg_string_free(url);
    size_t handled = 99;
    C_CHECK(atg_debug_server_poll(0, &handled) == ATG_OK && handled == 0);
    atg_debug_server_stop();
    C_CHECK(!atg_debug_server_is_running());

    atg_graph_destroy(g);
    return 0;
}
