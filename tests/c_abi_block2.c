#include "atomicgraph/atg_c.h"
#include <stdalign.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#define C_CHECK(cond)                                                          \
    do {                                                                       \
        if (!(cond)) {                                                         \
            fprintf(stderr, "%s:%d: CHECK FAILED: %s (last_err=%s)\n",         \
                    __FILE__, __LINE__, #cond, atg_last_error_message());      \
            exit(EXIT_FAILURE);                                                \
        }                                                                      \
    } while (0)

typedef struct pair_t {
    int32_t x;
    int32_t y;
} pair_t;

typedef struct read_rule_ctx_t {
    atg_attr_id_t src;
    atg_type_id_t type;
    int* evals;
} read_rule_ctx_t;

static void add_ten_rule(atg_eval_ctx_t* ctx, void* raw) {
    read_rule_ctx_t* c = (read_rule_ctx_t*)raw;
    int32_t v = 0;
    C_CHECK(atg_eval_read(ctx, c->src, c->type, &v) == ATG_OK);
    if (c->evals) (*c->evals)++;
    int32_t out = v + 10;
    C_CHECK(atg_eval_set_output(ctx, &out) == ATG_OK);
}

typedef struct order_obs_ctx_t {
    int id;
    int* order;
    int* count;
    int* destroyed;
} order_obs_ctx_t;

static void order_obs_cb(void* raw) {
    order_obs_ctx_t* c = (order_obs_ctx_t*)raw;
    c->order[(*c->count)++] = c->id;
}

static void order_obs_destroy(void* raw) {
    order_obs_ctx_t* c = (order_obs_ctx_t*)raw;
    if (c->destroyed) (*c->destroyed)++;
    free(c);
}

typedef struct cross_inv_ctx_t {
    atg_attr_id_t last_attr;
    int count;
    int* destroyed;
} cross_inv_ctx_t;

static void cross_inv_cb(atg_attr_id_t attr, void* raw) {
    cross_inv_ctx_t* c = (cross_inv_ctx_t*)raw;
    c->last_attr = attr;
    c->count++;
}

static void cross_inv_destroy(void* raw) {
    cross_inv_ctx_t* c = (cross_inv_ctx_t*)raw;
    if (c->destroyed) (*c->destroyed)++;
    free(c);
}

static void test_indirect_and_offset(void) {
    atg_graph_t* g = NULL;
    C_CHECK(atg_graph_create(&g) == ATG_OK);
    atg_subgraph_id_t root = ATG_SUBGRAPH_NIL;
    C_CHECK(atg_graph_root_subgraph(g, &root) == ATG_OK);

    atg_type_desc_t i32_desc = {
        .struct_size = sizeof(atg_type_desc_t),
        .size = sizeof(int32_t), .align = alignof(int32_t),
        .flags = ATG_TYPE_FLAG_POD, .name = "int32"
    };
    atg_type_desc_t pair_desc = {
        .struct_size = sizeof(atg_type_desc_t),
        .size = sizeof(pair_t), .align = alignof(pair_t),
        .flags = ATG_TYPE_FLAG_POD, .name = "pair"
    };
    atg_type_id_t i32_type = ATG_TYPE_NIL, pair_type = ATG_TYPE_NIL;
    C_CHECK(atg_type_register(g, &i32_desc, &i32_type) == ATG_OK);
    C_CHECK(atg_type_register(g, &pair_desc, &pair_type) == ATG_OK);

    /* Indirect attribute: create, redirect, dependency, reset. */
    int32_t v1 = 1, v2 = 2, dep_val = 99;
    atg_attr_id_t a1 = ATG_ATTR_NIL, a2 = ATG_ATTR_NIL, dep = ATG_ATTR_NIL, ind = ATG_ATTR_NIL;
    C_CHECK(atg_attr_create_input(g, root, i32_type, ATG_COMPARE_BITWISE, &v1, &a1) == ATG_OK);
    C_CHECK(atg_attr_create_input(g, root, i32_type, ATG_COMPARE_BITWISE, &v2, &a2) == ATG_OK);
    C_CHECK(atg_attr_create_input(g, root, i32_type, ATG_COMPARE_BITWISE, &dep_val, &dep) == ATG_OK);
    C_CHECK(atg_attr_create_indirect(g, root, a1, sizeof(int32_t), &ind) == ATG_OK);

    atg_attr_id_t src = ATG_ATTR_NIL;
    C_CHECK(atg_indirect_get_source(g, ind, &src) == ATG_OK && src == a1);
    int32_t got = 0;
    C_CHECK(atg_attr_get_value(g, ind, i32_type, &got) == ATG_OK && got == 1);

    C_CHECK(atg_indirect_set_source(g, ind, a2) == ATG_OK);
    C_CHECK(atg_indirect_get_source(g, ind, &src) == ATG_OK && src == a2);
    C_CHECK(atg_attr_get_value(g, ind, i32_type, &got) == ATG_OK && got == 2);

    C_CHECK(atg_indirect_set_dependency(g, ind, dep) == ATG_OK);
    atg_attr_id_t got_dep = ATG_ATTR_NIL;
    C_CHECK(atg_indirect_get_dependency(g, ind, &got_dep) == ATG_OK && got_dep == dep);

    C_CHECK(atg_indirect_reset_source(g, ind) == ATG_OK);
    C_CHECK(atg_indirect_get_source(g, ind, &src) == ATG_OK && src == a1);
    C_CHECK(atg_attr_get_value(g, ind, i32_type, &got) == ATG_OK && got == 1);

    /* Field offset: changing x does NOT re-evaluate a reader of y; changing y DOES. */
    pair_t p = {10, 20};
    atg_attr_id_t pair_in = ATG_ATTR_NIL, off_y = ATG_ATTR_NIL, reader = ATG_ATTR_NIL;
    C_CHECK(atg_attr_create_input(g, root, pair_type, ATG_COMPARE_BITWISE, &p, &pair_in) == ATG_OK);
    C_CHECK(atg_attr_create_offset(g, root, pair_in, i32_type, offsetof(pair_t, y), ATG_COMPARE_BITWISE, &off_y) == ATG_OK);

    int evals = 0;
    read_rule_ctx_t* rctx = (read_rule_ctx_t*)malloc(sizeof(read_rule_ctx_t));
    rctx->src = off_y; rctx->type = i32_type; rctx->evals = &evals;
    atg_rule_desc_t rdesc = {
        .struct_size = sizeof(atg_rule_desc_t),
        .value_type = i32_type, .compare_mode = ATG_COMPARE_BITWISE,
        .eval = add_ten_rule, .rule_ctx = rctx, .destroy_ctx = free
    };
    C_CHECK(atg_attr_create_rule(g, root, &rdesc, &reader) == ATG_OK);
    C_CHECK(atg_attr_get_value(g, reader, i32_type, &got) == ATG_OK && got == 30 && evals == 1);

    /* Mutate x only: reader of y must NOT re-evaluate. */
    pair_t p_x = {99, 20};
    bool changed = false;
    C_CHECK(atg_attr_set_value(g, pair_in, pair_type, &p_x, &changed) == ATG_OK && changed);
    C_CHECK(atg_attr_get_value(g, reader, i32_type, &got) == ATG_OK && got == 30 && evals == 1);

    /* Mutate y: reader of y MUST re-evaluate. */
    pair_t p_y = {99, 50};
    C_CHECK(atg_attr_set_value(g, pair_in, pair_type, &p_y, &changed) == ATG_OK && changed);
    C_CHECK(atg_attr_get_value(g, reader, i32_type, &got) == ATG_OK && got == 60 && evals == 2);

    /* Direct write to offset attribute is rejected. */
    int32_t bad = 7;
    C_CHECK(atg_attr_set_value(g, off_y, i32_type, &bad, &changed) == ATG_ERR_INVALID_HANDLE);

    atg_graph_destroy(g);
}

static void test_weak_contexts_observers_and_dag(void) {
    uint32_t maj = 0, min = 0;
    atg_abi_version(&maj, &min);
    C_CHECK(maj == 1 && min >= 1);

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

    /* Weak handle survives owner subgraph death cleanly. */
    atg_subgraph_id_t sg = ATG_SUBGRAPH_NIL;
    C_CHECK(atg_subgraph_create(g, root, &sg) == ATG_OK);
    int32_t init = 77;
    atg_attr_id_t a = ATG_ATTR_NIL;
    C_CHECK(atg_attr_create_input(g, sg, i32_type, ATG_COMPARE_BITWISE, &init, &a) == ATG_OK);
    C_CHECK(atg_attr_validate(g, a) == ATG_OK);

    atg_weak_attr_id_t w = ATG_WEAK_ATTR_NIL;
    C_CHECK(atg_weak_create(g, a, &w) == ATG_OK && w != ATG_WEAK_ATTR_NIL);
    atg_attr_id_t resolved = ATG_ATTR_NIL;
    C_CHECK(atg_weak_resolve(g, w, &resolved) == ATG_OK && resolved == a);
    int32_t got = 0;
    bool has_val = false;
    C_CHECK(atg_weak_get_value(g, w, i32_type, &got, &has_val) == ATG_OK && has_val && got == 77);
    has_val = false;
    C_CHECK(atg_weak_get_value(g, w, i32_type, NULL, &has_val) == ATG_OK && has_val);

    /* An indirect attribute that is given no source goes back to its first one, or to nothing if it is gone. */
    atg_attr_id_t ind = ATG_ATTR_NIL, other = ATG_ATTR_NIL, source = ATG_ATTR_NIL;
    atg_weak_attr_id_t w_ind = ATG_WEAK_ATTR_NIL;
    C_CHECK(atg_attr_create_input(g, root, i32_type, ATG_COMPARE_BITWISE, &init, &other) == ATG_OK);
    C_CHECK(atg_attr_create_indirect(g, root, a, sizeof(int32_t), &ind) == ATG_OK);
    C_CHECK(atg_weak_create(g, ind, &w_ind) == ATG_OK);
    C_CHECK(atg_indirect_set_source(g, ind, other) == ATG_OK);
    C_CHECK(atg_indirect_get_source(g, ind, &source) == ATG_OK && source == other);
    C_CHECK(atg_indirect_set_source(g, ind, ATG_ATTR_NIL) == ATG_OK);
    C_CHECK(atg_indirect_get_source(g, ind, &source) == ATG_OK && source == a);

    C_CHECK(atg_subgraph_invalidate(g, sg) == ATG_OK);
    C_CHECK(atg_indirect_get_source(g, ind, &source) == ATG_OK && source == ATG_ATTR_NIL);
    C_CHECK(atg_attr_validate(g, ind) == ATG_OK);
    C_CHECK(atg_attr_get_value(g, ind, i32_type, &got) != ATG_OK);
    C_CHECK(atg_weak_resolve(g, w_ind, &resolved) == ATG_OK && resolved == ind);
    C_CHECK(atg_weak_get_value(g, w_ind, i32_type, NULL, &has_val) == ATG_OK && !has_val);
    C_CHECK(atg_weak_resolve(g, w, &resolved) == ATG_OK && resolved == ATG_ATTR_NIL);
    C_CHECK(atg_weak_get_value(g, w, i32_type, &got, &has_val) == ATG_OK && !has_val);
    C_CHECK(atg_attr_validate(g, a) == ATG_ERR_INVALID_HANDLE);

    /* Shared context + cross-context invalidation callback + deferred LIFO batch. */
    atg_context_t* ctx = NULL;
    C_CHECK(atg_context_create_shared(g, &ctx) == ATG_OK);
    int inv_cb_destroyed = 0;
    cross_inv_ctx_t* inv_ctx = (cross_inv_ctx_t*)calloc(1, sizeof(cross_inv_ctx_t));
    inv_ctx->destroyed = &inv_cb_destroyed;
    C_CHECK(atg_context_set_invalidation_callback(ctx, cross_inv_cb, inv_ctx, cross_inv_destroy) == ATG_OK);

    atg_subgraph_id_t c_sg1 = ATG_SUBGRAPH_NIL, c_sg2 = ATG_SUBGRAPH_NIL;
    C_CHECK(atg_context_create_subgraph(ctx, root, &c_sg1) == ATG_OK);
    C_CHECK(atg_context_create_subgraph(ctx, root, &c_sg2) == ATG_OK);

    /* DAG queries & flags. */
    C_CHECK(atg_subgraph_add_child(g, c_sg1, c_sg2, 2) == ATG_OK);
    bool is_anc = false;
    C_CHECK(atg_subgraph_is_ancestor(g, c_sg1, c_sg2, &is_anc) == ATG_OK && is_anc);
    size_t child_cnt = 0;
    C_CHECK(atg_subgraph_child_count(g, c_sg1, &child_cnt) == ATG_OK && child_cnt == 1);
    atg_subgraph_id_t got_child = ATG_SUBGRAPH_NIL;
    uint8_t got_tag = 0;
    C_CHECK(atg_subgraph_get_child(g, c_sg1, 0, &got_child, &got_tag) == ATG_OK && got_child == c_sg2 && got_tag == 2);
    C_CHECK(atg_subgraph_remove_child(g, c_sg1, c_sg2) == ATG_OK);

    /* Cross-context chain (root_in -> ctx_rule -> ctx_leaf) triggers ctx invalidation callback on mutation. */
    int32_t rv = 5;
    atg_attr_id_t root_in = ATG_ATTR_NIL, ctx_rule = ATG_ATTR_NIL, ctx_leaf = ATG_ATTR_NIL;
    C_CHECK(atg_attr_create_input(g, root, i32_type, ATG_COMPARE_BITWISE, &rv, &root_in) == ATG_OK);
    read_rule_ctx_t* rctx = (read_rule_ctx_t*)malloc(sizeof(read_rule_ctx_t));
    rctx->src = root_in; rctx->type = i32_type; rctx->evals = NULL;
    atg_rule_desc_t rdesc = {
        .struct_size = sizeof(atg_rule_desc_t),
        .value_type = i32_type, .compare_mode = ATG_COMPARE_BITWISE,
        .eval = add_ten_rule, .rule_ctx = rctx, .destroy_ctx = free
    };
    C_CHECK(atg_attr_create_rule(g, c_sg1, &rdesc, &ctx_rule) == ATG_OK);
    read_rule_ctx_t* lctx = (read_rule_ctx_t*)malloc(sizeof(read_rule_ctx_t));
    lctx->src = ctx_rule; lctx->type = i32_type; lctx->evals = NULL;
    atg_rule_desc_t ldesc = {
        .struct_size = sizeof(atg_rule_desc_t),
        .value_type = i32_type, .compare_mode = ATG_COMPARE_BITWISE,
        .eval = add_ten_rule, .rule_ctx = lctx, .destroy_ctx = free
    };
    C_CHECK(atg_attr_create_rule(g, c_sg1, &ldesc, &ctx_leaf) == ATG_OK);
    C_CHECK(atg_attr_set_flags(g, ctx_rule, 0x04u) == ATG_OK);
    uint8_t fl = 0;
    C_CHECK(atg_attr_get_flags(g, ctx_rule, &fl) == ATG_OK && fl == 0x04u);
    bool inter = false;
    C_CHECK(atg_subgraph_intersects(g, c_sg1, 0x04u, &inter) == ATG_OK && inter);
    C_CHECK(atg_attr_get_value(g, ctx_leaf, i32_type, &got) == ATG_OK && got == 25);

    int32_t rv2 = 8;
    bool changed = false;
    C_CHECK(atg_attr_set_value(g, root_in, i32_type, &rv2, &changed) == ATG_OK && changed);
    C_CHECK(inv_ctx->count == 1 && inv_ctx->last_attr == root_in);

    bool is_dirty = false;
    C_CHECK(atg_subgraph_is_dirty(g, c_sg1, 0x04u, &is_dirty) == ATG_OK && is_dirty);
    C_CHECK(atg_subgraph_update(g, c_sg1, 0x04u) == ATG_OK);
    C_CHECK(atg_subgraph_is_dirty(g, c_sg1, 0x04u, &is_dirty) == ATG_OK && !is_dirty);

    /* Subgraph observers + LIFO batch invalidation on context_invalidate. */
    int order[2] = {0, 0};
    int order_cnt = 0;
    int obs_destroyed = 0;
    order_obs_ctx_t* o1 = (order_obs_ctx_t*)malloc(sizeof(order_obs_ctx_t));
    o1->id = 1; o1->order = order; o1->count = &order_cnt; o1->destroyed = &obs_destroyed;
    order_obs_ctx_t* o2 = (order_obs_ctx_t*)malloc(sizeof(order_obs_ctx_t));
    o2->id = 2; o2->order = order; o2->count = &order_cnt; o2->destroyed = &obs_destroyed;
    atg_unique_id_t t1 = 0, t2 = 0;
    C_CHECK(atg_subgraph_add_observer(g, c_sg1, order_obs_cb, o1, order_obs_destroy, &t1) == ATG_OK);
    C_CHECK(atg_subgraph_add_observer(g, c_sg2, order_obs_cb, o2, order_obs_destroy, &t2) == ATG_OK);

    uint64_t ctx_id = 0, graph_id = 0;
    C_CHECK(atg_context_get_counter(ctx, ATG_COUNTER_CONTEXT_ID, &ctx_id) == ATG_OK && ctx_id > 0);
    C_CHECK(atg_graph_get_counter(g, ATG_COUNTER_GRAPH_ID, &graph_id) == ATG_OK && graph_id > 0);

    C_CHECK(atg_context_invalidate(ctx) == ATG_OK);
    C_CHECK(order_cnt == 2 && order[0] == 2 && order[1] == 1);
    C_CHECK(obs_destroyed == 2);

    atg_context_destroy(ctx);
    C_CHECK(inv_cb_destroyed == 1);

    atg_graph_destroy(g);
}

int main(void) {
    test_indirect_and_offset();
    test_weak_contexts_observers_and_dag();
    return 0;
}
