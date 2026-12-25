/* C ABI checks for the batch-B surface: external with-update, description
 * options, profile event spans, and the live tracing recorder. */
#include "atomicgraph/atg_c.h"
#include <stdalign.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifdef _WIN32
#define TRACE_PATH "atg_c_abi_batch_b.ag-trace"
#else
#define TRACE_PATH "/tmp/atg_c_abi_batch_b.ag-trace"
#endif

#define CHECK(cond) \
    do { \
        if (!(cond)) { \
            fprintf(stderr, "%s:%d: CHECK FAILED: %s (last_err=%s)\n", __FILE__, __LINE__, #cond, \
                    atg_last_error_message()); \
            exit(EXIT_FAILURE); \
        } \
    } while (0)

static unsigned with_update_calls = 0;
static void count_with_update(void* user_ctx) {
    (void)user_ctx;
    ++with_update_calls;
}

typedef struct add_in_ctx_t {
    atg_attr_id_t src;
    atg_type_id_t type;
    int32_t runs;
} add_in_ctx_t;

static void add_in_rule_eval(atg_eval_ctx_t* ctx, void* raw) {
    add_in_ctx_t* c = (add_in_ctx_t*)raw;
    c->runs++;
    int32_t v = 0;
    CHECK(atg_eval_read(ctx, c->src, c->type, &v) == ATG_OK);
    int32_t out = v + 1;
    CHECK(atg_eval_set_output(ctx, &out) == ATG_OK);
}

typedef struct cancel_chain_ctx_t {
    atg_attr_id_t src;
    atg_type_id_t type;
    int32_t runs;
    bool saw_cancelled;
} cancel_chain_ctx_t;

static void cabi_cancel_leaf_eval(atg_eval_ctx_t* ctx, void* raw) {
    cancel_chain_ctx_t* c = (cancel_chain_ctx_t*)raw;
    c->runs++;
    int32_t v = 0;
    CHECK(atg_eval_read(ctx, c->src, c->type, &v) == ATG_OK);
    if (v == 7 && c->runs > 1) {
        CHECK(atg_eval_cancel_update(ctx) == ATG_OK);
        CHECK(atg_eval_was_cancelled(ctx, &c->saw_cancelled) == ATG_OK);
        return;
    }
    int32_t out = v + 10;
    CHECK(atg_eval_set_output(ctx, &out) == ATG_OK);
}

static void cabi_cancel_pass_eval(atg_eval_ctx_t* ctx, void* raw) {
    cancel_chain_ctx_t* c = (cancel_chain_ctx_t*)raw;
    c->runs++;
    int32_t v = 0;
    CHECK(atg_eval_read(ctx, c->src, c->type, &v) == ATG_OK);
    CHECK(atg_eval_was_cancelled(ctx, &c->saw_cancelled) == ATG_OK);
    int32_t out = v * 3;
    CHECK(atg_eval_set_output(ctx, &out) == ATG_OK);
}

int main(void) {
    atg_graph_t* g = NULL;
    CHECK(atg_graph_create(&g) == ATG_OK);
    atg_subgraph_id_t root = ATG_SUBGRAPH_NIL;
    CHECK(atg_graph_root_subgraph(g, &root) == ATG_OK);
    atg_type_id_t i32_type = 0;
    atg_type_desc_t desc = {
        .struct_size = sizeof(atg_type_desc_t),
        .size = sizeof(int32_t),
        .align = alignof(int32_t),
        .flags = ATG_TYPE_FLAG_POD,
        .name = "int32"
    };
    CHECK(atg_type_register(g, &desc, &i32_type) == ATG_OK);

    /* 1. External with-update. */
    int32_t start = 7;
    atg_attr_id_t input = ATG_ATTR_NIL;
    CHECK(atg_attr_create_input(g, root, i32_type, ATG_COMPARE_BITWISE, &start, &input) == ATG_OK);
    CHECK(atg_attr_with_update(g, input, count_with_update, NULL) == ATG_OK);
    CHECK(with_update_calls == 1);
    CHECK(atg_attr_with_update(g, ATG_ATTR_NIL, count_with_update, NULL) != ATG_OK);

    /* 2. Description with values and truncation. */
    atg_string_t text = {NULL, 0};
    CHECK(atg_graph_copy_description_ex(g, 1, 0, &text) == ATG_OK);
    CHECK(strstr(text.data, "value=7") != NULL);
    atg_string_free(text);
    CHECK(atg_graph_copy_description_ex(g, 0, 0, &text) == ATG_OK);
    CHECK(strstr(text.data, "value=") == NULL);
    atg_string_free(text);

    CHECK(atg_graph_copy_dict_description(g, 0, &text) == ATG_OK);
    CHECK(strstr(text.data, "\"version\":2") != NULL);
    CHECK(strstr(text.data, "\"value\":") == NULL);
    atg_string_free(text);
    CHECK(atg_graph_copy_dict_description(g, 1, &text) == ATG_OK);
    CHECK(strstr(text.data, "\"value\":") != NULL);
    atg_string_free(text);

    /* 3. Profile event spans: balanced pairs succeed, unbalanced end fails. */
    CHECK(atg_profile_begin_event(g, "phase") == ATG_OK);
    CHECK(atg_profile_end_event(g) == ATG_OK);
    CHECK(atg_profile_begin_event(g, "outer") == ATG_OK);
    CHECK(atg_profile_begin_event(g, "inner") == ATG_OK);
    CHECK(atg_profile_end_event(g) == ATG_OK);
    CHECK(atg_profile_end_event(g) == ATG_OK);
    CHECK(atg_profile_end_event(g) != ATG_OK);

    /* 4. Live tracing recorder. */
    bool active = true;
    CHECK(atg_trace_is_active(g, &active) == ATG_OK && !active);
    CHECK(atg_trace_start(g, TRACE_PATH, ATG_TRACE_MASK_ALL) == ATG_OK);
    CHECK(atg_trace_is_active(g, &active) == ATG_OK && active);
    CHECK(atg_trace_event_enabled(g, (atg_trace_mask_t)1 << ATG_TRACE_SET_VALUE, &active) == ATG_OK && active);

    int32_t next = 9;
    bool changed = false;
    CHECK(atg_attr_set_value(g, input, i32_type, &next, &changed) == ATG_OK && changed);
    CHECK(atg_trace_sync(g) == ATG_OK);
    atg_string_t path = {NULL, 0};
    CHECK(atg_trace_copy_path(g, &path) == ATG_OK);
    CHECK(strcmp(path.data, TRACE_PATH) == 0);
    atg_string_free(path);
    FILE* f = fopen(TRACE_PATH, "r");
    CHECK(f != NULL);
    char header[32] = {0};
    CHECK(fgets(header, sizeof(header), f) == header);
    CHECK(strncmp(header, "AGTRACE v1", 10) == 0);
    fclose(f);

    CHECK(atg_trace_reset(g) == ATG_OK);
    CHECK(atg_trace_stop(g) == ATG_OK);
    CHECK(atg_trace_is_active(g, &active) == ATG_OK && !active);

    /* 5. Explicit add_input (non-always prunes after next eval; always persists). */
    int32_t dep_val = 100;
    atg_attr_id_t dep = ATG_ATTR_NIL;
    CHECK(atg_attr_create_input(g, root, i32_type, ATG_COMPARE_BITWISE, &dep_val, &dep) == ATG_OK);
    add_in_ctx_t rctx = { .src = input, .type = i32_type, .runs = 0 };
    atg_rule_desc_t rdesc = {
        .struct_size = sizeof(atg_rule_desc_t),
        .value_type = i32_type,
        .compare_mode = ATG_COMPARE_BITWISE,
        .eval = add_in_rule_eval,
        .rule_ctx = &rctx
    };
    atg_attr_id_t rule_id = ATG_ATTR_NIL;
    CHECK(atg_attr_create_rule(g, root, &rdesc, &rule_id) == ATG_OK);
    int32_t out_val = 0;
    CHECK(atg_attr_get_value(g, rule_id, i32_type, &out_val) == ATG_OK && out_val == 10 && rctx.runs == 1);
    CHECK(atg_attr_add_input(g, rule_id, dep, false) == ATG_OK);
    dep_val = 101;
    CHECK(atg_attr_set_value(g, dep, i32_type, &dep_val, NULL) == ATG_OK);
    CHECK(atg_attr_get_value(g, rule_id, i32_type, &out_val) == ATG_OK && rctx.runs == 2);
    dep_val = 102;
    CHECK(atg_attr_set_value(g, dep, i32_type, &dep_val, NULL) == ATG_OK);
    CHECK(atg_attr_get_value(g, rule_id, i32_type, &out_val) == ATG_OK && rctx.runs == 2);

    /* 6. C ABI 3-deep cancellation propagation through nested atg_eval_read (CANCEL 2076). */
    int32_t csrc_val = 5;
    atg_attr_id_t csrc = ATG_ATTR_NIL;
    CHECK(atg_attr_create_input(g, root, i32_type, ATG_COMPARE_BITWISE, &csrc_val, &csrc) == ATG_OK);
    cancel_chain_ctx_t cctx = { .src = csrc, .type = i32_type, .runs = 0, .saw_cancelled = false };
    atg_rule_desc_t cdesc = {
        .struct_size = sizeof(atg_rule_desc_t),
        .value_type = i32_type,
        .compare_mode = ATG_COMPARE_BITWISE,
        .eval = cabi_cancel_leaf_eval,
        .rule_ctx = &cctx
    };
    atg_attr_id_t cleaf = ATG_ATTR_NIL;
    CHECK(atg_attr_create_rule(g, root, &cdesc, &cleaf) == ATG_OK);

    cancel_chain_ctx_t mctx = { .src = cleaf, .type = i32_type, .runs = 0, .saw_cancelled = false };
    atg_rule_desc_t mdesc = {
        .struct_size = sizeof(atg_rule_desc_t),
        .value_type = i32_type,
        .compare_mode = ATG_COMPARE_BITWISE,
        .eval = cabi_cancel_pass_eval,
        .rule_ctx = &mctx
    };
    atg_attr_id_t cmid = ATG_ATTR_NIL;
    CHECK(atg_attr_create_rule(g, root, &mdesc, &cmid) == ATG_OK);

    cancel_chain_ctx_t octx = { .src = cmid, .type = i32_type, .runs = 0, .saw_cancelled = false };
    atg_rule_desc_t odesc = {
        .struct_size = sizeof(atg_rule_desc_t),
        .value_type = i32_type,
        .compare_mode = ATG_COMPARE_BITWISE,
        .eval = cabi_cancel_pass_eval,
        .rule_ctx = &octx
    };
    atg_attr_id_t couter = ATG_ATTR_NIL;
    CHECK(atg_attr_create_rule(g, root, &odesc, &couter) == ATG_OK);

    int32_t cv = 0;
    CHECK(atg_attr_get_value(g, cleaf, i32_type, &cv) == ATG_OK && cv == 15 && cctx.runs == 1);
    csrc_val = 7;
    CHECK(atg_attr_set_value(g, csrc, i32_type, &csrc_val, NULL) == ATG_OK);
    CHECK(atg_attr_get_value(g, couter, i32_type, &cv) == ATG_OK && cv == 135);
    CHECK(cctx.runs == 2 && mctx.runs == 1 && octx.runs == 1);
    CHECK(cctx.saw_cancelled && mctx.saw_cancelled && octx.saw_cancelled);
    enum { VALUE_STATE_DIRTY = 1u << 0 };
    uint8_t outer_state = 0;
    CHECK(atg_attr_get_value_state(g, couter, &outer_state) == ATG_OK);
    CHECK((outer_state & VALUE_STATE_DIRTY) != 0);

    csrc_val = 3;
    CHECK(atg_attr_set_value(g, csrc, i32_type, &csrc_val, NULL) == ATG_OK);
    CHECK(atg_attr_get_value(g, cleaf, i32_type, &cv) == ATG_OK && cv == 13);
    CHECK(atg_attr_get_value(g, cmid, i32_type, &cv) == ATG_OK && cv == 39);
    CHECK(atg_attr_get_value(g, couter, i32_type, &cv) == ATG_OK && cv == 117);
    CHECK(cctx.runs == 3 && mctx.runs == 2 && octx.runs == 2);

    atg_graph_destroy(g);
    g = NULL;
    remove(TRACE_PATH);
    printf("c_abi_batch_b: all checks passed\n");
    return 0;
}
