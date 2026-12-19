/* C ABI checks for the native-schema trace table: install, receive events from
 * graph activity, and clear. */
#include "atomicgraph/atg_c.h"
#include <stdalign.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define CHECK(cond) \
    do { \
        if (!(cond)) { \
            fprintf(stderr, "%s:%d: CHECK FAILED: %s (last_err=%s)\n", __FILE__, __LINE__, #cond, \
                    atg_last_error_message()); \
            exit(EXIT_FAILURE); \
        } \
    } while (0)

static unsigned n_added = 0, n_edge = 0, n_set_value = 0, n_end_node = 0, n_begin_node = 0;

/* Minimal rule body: reads one int32 input and outputs it plus ten. */
typedef struct read_rule_ctx_t {
    atg_attr_id_t src;
    atg_type_id_t type;
    int* evals;
} read_rule_ctx_t;

static void add_ten_rule(atg_eval_ctx_t* ctx, void* raw) {
    read_rule_ctx_t* r = (read_rule_ctx_t*)raw;
    int32_t value = 0;
    if (atg_eval_read(ctx, r->src, r->type, &value) != ATG_OK) abort();
    int32_t out = value + 10;
    atg_eval_set_output(ctx, &out);
}

static void on_node_added(void* ctx, atg_attr_id_t attr) {
    (void)ctx; (void)attr;
    ++n_added;
}
static void on_node_add_edge(void* ctx, atg_attr_id_t a, atg_attr_id_t b, uint8_t options) {
    (void)ctx; (void)a; (void)b; (void)options;
    ++n_edge;
}
static void on_node_set_value(void* ctx, atg_attr_id_t a, const void* value) {
    (void)ctx; (void)a; (void)value; /* The pointer addresses the engine's std::any. */
    ++n_set_value;
}
static void on_begin_node_update(void* ctx, atg_attr_id_t a) {
    (void)ctx; (void)a;
    ++n_begin_node;
}
static void on_end_node_update(void* ctx, atg_attr_id_t a, bool changed) {
    (void)ctx; (void)a;
    if (changed) ++n_end_node;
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

    atg_trace_table_t table;
    memset(&table, 0, sizeof(table));
    table.version = 0;
    table.node_added = on_node_added;
    table.node_add_edge = on_node_add_edge;
    table.node_set_value = on_node_set_value;
    table.begin_node_update = on_begin_node_update;
    table.end_node_update = on_end_node_update;
    CHECK(atg_graph_set_trace_table(g, &table, NULL, NULL) == ATG_OK);

    int32_t start = 5;
    atg_attr_id_t source = ATG_ATTR_NIL;
    CHECK(atg_attr_create_input(g, root, i32_type, ATG_COMPARE_BITWISE, &start, &source) == ATG_OK);
    CHECK(n_added == 1);
    CHECK(n_set_value == 1);

    atg_attr_id_t rule = ATG_ATTR_NIL;
    read_rule_ctx_t* rctx = (read_rule_ctx_t*)malloc(sizeof(read_rule_ctx_t));
    rctx->src = source; rctx->type = i32_type; rctx->evals = NULL;
    atg_rule_desc_t rdesc = {
        .struct_size = sizeof(atg_rule_desc_t),
        .value_type = i32_type, .compare_mode = ATG_COMPARE_BITWISE,
        .eval = add_ten_rule, .rule_ctx = rctx, .destroy_ctx = free
    };
    CHECK(atg_attr_create_rule(g, root, &rdesc, &rule) == ATG_OK);
    CHECK(n_added == 2);

    int32_t got = 0;
    CHECK(atg_attr_get_value(g, rule, i32_type, &got) == ATG_OK && got == 15);
    CHECK(n_edge >= 1);        /* The body read recorded an edge. */
    CHECK(n_begin_node >= 1);  /* The rule frame began. */
    CHECK(n_end_node >= 1);    /* The rule committed a new value. */

    /* Clearing the table stops delivery. */
    CHECK(atg_graph_set_trace_table(g, NULL, NULL, NULL) == ATG_OK);
    unsigned addedBefore = n_added;
    int32_t other = 3;
    atg_attr_id_t extra = ATG_ATTR_NIL;
    CHECK(atg_attr_create_input(g, root, i32_type, ATG_COMPARE_BITWISE, &other, &extra) == ATG_OK);
    CHECK(n_added == addedBefore);

    atg_graph_destroy(g);
    printf("c_abi_native_trace: all checks passed\n");
    return 0;
}
