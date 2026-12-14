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

typedef struct read_ctx_t {
    atg_attr_id_t src;
    atg_type_id_t type;
    int* evals;
} read_ctx_t;

static void triple_rule(atg_eval_ctx_t* ctx, void* raw) {
    read_ctx_t* c = (read_ctx_t*)raw;
    int32_t v = 0;
    C_CHECK(atg_eval_read(ctx, c->src, c->type, &v) == ATG_OK);
    (*c->evals)++;
    int32_t out = v * 3;
    C_CHECK(atg_eval_set_output(ctx, &out) == ATG_OK);
}

typedef struct cancel_ctx_t {
    atg_attr_id_t src;
    atg_type_id_t type;
    int* evals;
    bool initialized;
} cancel_ctx_t;

static void cancel_rule(atg_eval_ctx_t* ctx, void* raw) {
    cancel_ctx_t* c = (cancel_ctx_t*)raw;
    (*c->evals)++;
    int32_t v = 0;
    C_CHECK(atg_eval_read(ctx, c->src, c->type, &v) == ATG_OK);
    if (v == 7) {
        if (!c->initialized) {
            c->initialized = true;
            int32_t init_val = 100;
            C_CHECK(atg_eval_set_output(ctx, &init_val) == ATG_OK);
        } else {
            C_CHECK(atg_eval_cancel_update(ctx) == ATG_OK);
        }
        return;
    }
    c->initialized = true;
    int32_t out = v + 10;
    C_CHECK(atg_eval_set_output(ctx, &out) == ATG_OK);
}

int main(void) {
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

    /* Bug 1 (seed=100, 107): Offset intermediate change A -> B -> A must re-evaluate consumer (ec == 2). */
    {
        pair_t pA = {3, 3};
        pair_t pB = {0, 7};
        pair_t pA2 = {0, 3};
        atg_attr_id_t pair_in = ATG_ATTR_NIL, off_y = ATG_ATTR_NIL, consumer = ATG_ATTR_NIL;
        C_CHECK(atg_attr_create_input(g, root, pair_type, ATG_COMPARE_BITWISE, &pA, &pair_in) == ATG_OK);
        C_CHECK(atg_attr_create_offset(g, root, pair_in, i32_type, offsetof(pair_t, y), ATG_COMPARE_BITWISE, &off_y) == ATG_OK);

        int evals = 0;
        read_ctx_t* rctx = (read_ctx_t*)malloc(sizeof(read_ctx_t));
        rctx->src = off_y; rctx->type = i32_type; rctx->evals = &evals;
        atg_rule_desc_t rdesc = {
            .struct_size = sizeof(atg_rule_desc_t),
            .value_type = i32_type, .compare_mode = ATG_COMPARE_BITWISE,
            .eval = triple_rule, .rule_ctx = rctx, .destroy_ctx = free
        };
        C_CHECK(atg_attr_create_rule(g, root, &rdesc, &consumer) == ATG_OK);

        int32_t out = 0;
        C_CHECK(atg_attr_get_value(g, consumer, i32_type, &out) == ATG_OK && out == 9 && evals == 1);

        /* A -> B -> A without intermediate read of consumer. */
        C_CHECK(atg_attr_set_value(g, pair_in, pair_type, &pB, NULL) == ATG_OK);
        C_CHECK(atg_attr_set_value(g, pair_in, pair_type, &pA2, NULL) == ATG_OK);

        /* Consumer MUST re-evaluate (ec == 2), matching native AttributeGraph and SwiftAttributeGraph. */
        C_CHECK(atg_attr_get_value(g, consumer, i32_type, &out) == ATG_OK && out == 9);
        C_CHECK(evals == 2);
    }

    /* Bug 2 (seed=139): WeakAttribute pointing to a live IndirectAttribute whose source died returns has_value=false. */
    {
        atg_subgraph_id_t sg = ATG_SUBGRAPH_NIL;
        C_CHECK(atg_subgraph_create(g, root, &sg) == ATG_OK);
        int32_t v = 42;
        atg_attr_id_t src = ATG_ATTR_NIL, ind = ATG_ATTR_NIL;
        C_CHECK(atg_attr_create_input(g, sg, i32_type, ATG_COMPARE_BITWISE, &v, &src) == ATG_OK);
        C_CHECK(atg_attr_create_indirect(g, root, src, sizeof(int32_t), &ind) == ATG_OK);

        atg_weak_attr_id_t w = ATG_WEAK_ATTR_NIL;
        C_CHECK(atg_weak_create(g, ind, &w) == ATG_OK);

        int32_t got = 0;
        bool has_val = false;
        C_CHECK(atg_weak_get_value(g, w, i32_type, &got, &has_val) == ATG_OK && has_val && got == 42);

        C_CHECK(atg_subgraph_invalidate(g, sg) == ATG_OK);

        /* ind is still live in root, but its source died -> weak_get_value must return ATG_OK with has_val=false. */
        has_val = true;
        C_CHECK(atg_weak_get_value(g, w, i32_type, &got, &has_val) == ATG_OK);
        C_CHECK(has_val == false);
    }

    /* Bug 3 (CANCEL seed=826, 1582): Downstream rule reading a cancelled/dirty rule stays dirty. */
    {
        int32_t s_init = 2;
        atg_attr_id_t src = ATG_ATTR_NIL, mid = ATG_ATTR_NIL, dst = ATG_ATTR_NIL;
        C_CHECK(atg_attr_create_input(g, root, i32_type, ATG_COMPARE_BITWISE, &s_init, &src) == ATG_OK);

        int mid_evals = 0, dst_evals = 0;
        cancel_ctx_t* mctx = (cancel_ctx_t*)malloc(sizeof(cancel_ctx_t));
        mctx->src = src; mctx->type = i32_type; mctx->evals = &mid_evals; mctx->initialized = false;
        atg_rule_desc_t mdesc = {
            .struct_size = sizeof(atg_rule_desc_t),
            .value_type = i32_type, .compare_mode = ATG_COMPARE_BITWISE,
            .eval = cancel_rule, .rule_ctx = mctx, .destroy_ctx = free
        };
        C_CHECK(atg_attr_create_rule(g, root, &mdesc, &mid) == ATG_OK);

        read_ctx_t* dctx = (read_ctx_t*)malloc(sizeof(read_ctx_t));
        dctx->src = mid; dctx->type = i32_type; dctx->evals = &dst_evals;
        atg_rule_desc_t ddesc = {
            .struct_size = sizeof(atg_rule_desc_t),
            .value_type = i32_type, .compare_mode = ATG_COMPARE_BITWISE,
            .eval = triple_rule, .rule_ctx = dctx, .destroy_ctx = free
        };
        C_CHECK(atg_attr_create_rule(g, root, &ddesc, &dst) == ATG_OK);

        int32_t out = 0;
        /* Initial eval of mid only: mid = 12 */
        C_CHECK(atg_attr_get_value(g, mid, i32_type, &out) == ATG_OK && out == 12);
        C_CHECK(mid_evals == 1 && dst_evals == 0);

        /* Trigger cancel on mid, then read dst for the first time:
           mid cancels (keeps 12, stays dirty); dst evaluates (36) and MUST stay dirty. */
        int32_t s_cancel = 7;
        C_CHECK(atg_attr_set_value(g, src, i32_type, &s_cancel, NULL) == ATG_OK);
        C_CHECK(atg_attr_get_value(g, dst, i32_type, &out) == ATG_OK && out == 36);
        C_CHECK(mid_evals == 2 && dst_evals == 1);

        /* Second read of dst while src is still 7: dst stayed dirty so it re-polls mid
           (mid_evals becomes 3); mid cancels without changing value, so dst_evals stays 1. */
        C_CHECK(atg_attr_get_value(g, dst, i32_type, &out) == ATG_OK && out == 36);
        C_CHECK(mid_evals == 3 && dst_evals == 1);

        /* Once src stops cancelling, mid produces 15 and dst re-evaluates to 45. */
        int32_t s_ok = 5;
        C_CHECK(atg_attr_set_value(g, src, i32_type, &s_ok, NULL) == ATG_OK);
        C_CHECK(atg_attr_get_value(g, dst, i32_type, &out) == ATG_OK && out == 45);
        C_CHECK(mid_evals == 4 && dst_evals == 2);
    }

    atg_graph_destroy(g);
    return 0;
}
