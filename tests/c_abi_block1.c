#include "atomicgraph/atg_c.h"
#include <stdalign.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define C_CHECK(cond)                                                          \
    do {                                                                       \
        if (!(cond)) {                                                         \
            fprintf(stderr, "%s:%d: CHECK FAILED: %s (last_err=%s)\n",         \
                    __FILE__, __LINE__, #cond, atg_last_error_message());      \
            exit(EXIT_FAILURE);                                                \
        }                                                                      \
    } while (0)

/* =========================================================================
 * Test types & callbacks
 * ========================================================================= */

static bool double_equal(const void* lhs, const void* rhs, void* ctx) {
    (void)ctx;
    double a = 0.0, b = 0.0;
    memcpy(&a, lhs, sizeof(double));
    memcpy(&b, rhs, sizeof(double));
    return a == b; /* +0.0 == -0.0 is true */
}

typedef struct tagged_t {
    int32_t value;
    int32_t tag;
} tagged_t;

static bool tagged_equal(const void* lhs, const void* rhs, void* ctx) {
    (void)ctx;
    const tagged_t* a = (const tagged_t*)lhs;
    const tagged_t* b = (const tagged_t*)rhs;
    return a->value == b->value; /* intentionally ignores `tag` */
}

/* Heap-backed non-POD type with strict 1:1 copy/destroy tracking. */
typedef struct heap_buf_t {
    char* data;
    size_t len;
    uint32_t magic; /* 0xA10C5AFE when live, 0xDEADDEAD after destroy */
} heap_buf_t;

static uint64_t g_heap_copies = 0;
static uint64_t g_heap_destroys = 0;
static int64_t g_heap_live = 0;

static heap_buf_t heap_buf_make(const char* text) {
    heap_buf_t b;
    b.len = strlen(text);
    b.data = (char*)malloc(b.len + 1);
    C_CHECK(b.data != NULL);
    memcpy(b.data, text, b.len + 1);
    b.magic = 0xA10C5AFEu;
    g_heap_copies++;
    g_heap_live++;
    return b;
}

static void heap_buf_copy_init(void* dst, const void* src, void* ctx) {
    (void)ctx;
    const heap_buf_t* s = (const heap_buf_t*)src;
    heap_buf_t* d = (heap_buf_t*)dst;
    C_CHECK(s->magic == 0xA10C5AFEu);
    d->len = s->len;
    d->data = (char*)malloc(s->len + 1);
    C_CHECK(d->data != NULL);
    memcpy(d->data, s->data, s->len + 1);
    d->magic = 0xA10C5AFEu;
    g_heap_copies++;
    g_heap_live++;
}

static void heap_buf_destroy(void* ptr, void* ctx) {
    (void)ctx;
    heap_buf_t* b = (heap_buf_t*)ptr;
    /* Fails immediately on double-destroy or uninitialized destroy. */
    C_CHECK(b->magic == 0xA10C5AFEu);
    free(b->data);
    b->data = NULL;
    b->len = 0;
    b->magic = 0xDEADDEADu;
    g_heap_destroys++;
    g_heap_live--;
}

static bool heap_buf_equal(const void* lhs, const void* rhs, void* ctx) {
    (void)ctx;
    const heap_buf_t* a = (const heap_buf_t*)lhs;
    const heap_buf_t* b = (const heap_buf_t*)rhs;
    C_CHECK(a->magic == 0xA10C5AFEu && b->magic == 0xA10C5AFEu);
    return a->len == b->len && memcmp(a->data, b->data, a->len) == 0;
}

typedef struct tracked_storage_t {
    size_t size;
    size_t align;
    int copies;
    int destroys;
    int live;
} tracked_storage_t;

typedef struct small_tracked_t {
    uint64_t value;
    uint32_t magic;
    uint8_t padding[12];
} small_tracked_t;

typedef struct large_tracked_t {
    _Alignas(32) uint64_t value;
    uint32_t magic;
    uint8_t padding[52];
} large_tracked_t;

static void tracked_copy(void* dst, const void* src, void* raw) {
    tracked_storage_t* state = (tracked_storage_t*)raw;
    C_CHECK((uintptr_t)dst % state->align == 0);
    C_CHECK(((const small_tracked_t*)src)->magic == 0xA10C5AFEu);
    memcpy(dst, src, state->size);
    state->copies++;
    state->live++;
}

static void tracked_destroy(void* ptr, void* raw) {
    tracked_storage_t* state = (tracked_storage_t*)raw;
    C_CHECK((uintptr_t)ptr % state->align == 0);
    C_CHECK(((small_tracked_t*)ptr)->magic == 0xA10C5AFEu);
    ((small_tracked_t*)ptr)->magic = 0xDEADDEADu;
    state->destroys++;
    state->live--;
    C_CHECK(state->live >= 0);
}

#ifdef _MSC_VER
typedef union atg_max_align_t {
    long long ll;
    long double ld;
    void* p;
} atg_max_align_t;
#else
typedef max_align_t atg_max_align_t;
#endif

static void test_small_and_overaligned_value_lifetimes(void) {
    const size_t sizes[] = {sizeof(small_tracked_t), sizeof(large_tracked_t)};
    const size_t aligns[] = {alignof(small_tracked_t), alignof(large_tracked_t)};
    C_CHECK(sizes[0] <= 32 && aligns[0] <= alignof(atg_max_align_t));
    C_CHECK(sizes[1] > 32 && aligns[1] > alignof(atg_max_align_t));

    for (int index = 0; index < 2; index++) {
        tracked_storage_t state = {.size = sizes[index], .align = aligns[index]};
        atg_graph_t* graph = NULL;
        C_CHECK(atg_graph_create(&graph) == ATG_OK);
        atg_subgraph_id_t root = ATG_SUBGRAPH_NIL;
        C_CHECK(atg_graph_root_subgraph(graph, &root) == ATG_OK);
        atg_type_desc_t desc = {
            .struct_size = sizeof(atg_type_desc_t), .size = state.size, .align = state.align,
            .flags = ATG_TYPE_FLAG_NONE, .name = "tracked_storage",
            .copy_init = tracked_copy, .destroy = tracked_destroy, .type_ctx = &state
        };
        atg_type_id_t type = ATG_TYPE_NIL;
        C_CHECK(atg_type_register(graph, &desc, &type) == ATG_OK);

        large_tracked_t source = {.value = 7, .magic = 0xA10C5AFEu};
        atg_attr_id_t attr = ATG_ATTR_NIL;
        C_CHECK(atg_attr_create_input(graph, root, type, ATG_COMPARE_BITWISE, &source, &attr) == ATG_OK);
        C_CHECK(state.live > 0 && state.copies - state.destroys == state.live);

        bool changed = true;
        C_CHECK(atg_attr_set_value(graph, attr, type, &source, &changed) == ATG_OK && !changed);
        source.value = 9;
        C_CHECK(atg_attr_set_value(graph, attr, type, &source, &changed) == ATG_OK && changed);
        large_tracked_t output = {0};
        C_CHECK(atg_attr_get_value(graph, attr, type, &output) == ATG_OK);
        C_CHECK(output.value == 9);
        tracked_destroy(&output, &state);

        atg_graph_destroy(graph);
        C_CHECK(state.live == 0 && state.copies == state.destroys);
    }
}

/* Rule contexts */
typedef struct counter_rule_ctx_t {
    atg_attr_id_t input;
    atg_type_id_t input_type;
    int* eval_count;
    int* ctx_destroyed;
} counter_rule_ctx_t;

static void destroy_counter_rule_ctx(void* raw) {
    counter_rule_ctx_t* c = (counter_rule_ctx_t*)raw;
    if (c->ctx_destroyed) (*c->ctx_destroyed)++;
    free(c);
}

static void double_observer_rule(atg_eval_ctx_t* ctx, void* raw) {
    counter_rule_ctx_t* c = (counter_rule_ctx_t*)raw;
    double v = 0.0;
    C_CHECK(atg_eval_read(ctx, c->input, c->input_type, &v) == ATG_OK);
    (*c->eval_count)++;
    int32_t out = *c->eval_count;
    C_CHECK(atg_eval_set_output(ctx, &out) == ATG_OK);
}

static void tagged_observer_rule(atg_eval_ctx_t* ctx, void* raw) {
    counter_rule_ctx_t* c = (counter_rule_ctx_t*)raw;
    tagged_t v;
    C_CHECK(atg_eval_read(ctx, c->input, c->input_type, &v) == ATG_OK);
    (*c->eval_count)++;
    int32_t out = v.value + (*c->eval_count) * 1000;
    C_CHECK(atg_eval_set_output(ctx, &out) == ATG_OK);
}

static void heap_observer_rule(atg_eval_ctx_t* ctx, void* raw) {
    counter_rule_ctx_t* c = (counter_rule_ctx_t*)raw;
    heap_buf_t v;
    C_CHECK(atg_eval_read(ctx, c->input, c->input_type, &v) == ATG_OK);
    (*c->eval_count)++;
    int32_t out = (int32_t)v.len + (*c->eval_count) * 1000;
    heap_buf_destroy(&v, NULL);
    C_CHECK(atg_eval_set_output(ctx, &out) == ATG_OK);
}

/* ResumableRule for 100,000-level cold chain */
typedef struct inc_resumable_ctx_t {
    atg_attr_id_t source;
    atg_type_id_t i64_type;
} inc_resumable_ctx_t;

static int64_t g_resumable_ctx_live = 0;

static void destroy_inc_resumable_ctx(void* raw) {
    g_resumable_ctx_live--;
    free(raw);
}

static atg_rule_step_t inc_resumable_step(atg_eval_ctx_t* ctx, void* raw) {
    inc_resumable_ctx_t* c = (inc_resumable_ctx_t*)raw;
    int64_t v = 0;
    bool ready = false;
    C_CHECK(atg_eval_poll(ctx, c->source, c->i64_type, &v, &ready) == ATG_OK);
    if (!ready) {
        atg_rule_step_t step = {ATG_RULE_STEP_NEEDS_INPUT, c->source};
        return step;
    }
    int64_t out = v + 1;
    C_CHECK(atg_eval_set_output(ctx, &out) == ATG_OK);
    atg_rule_step_t done = {ATG_RULE_STEP_FINISHED, ATG_ATTR_NIL};
    return done;
}

static void destroy_int_type_ctx(void* raw) {
    int* flag = (int*)raw;
    (*flag)++;
}

/* =========================================================================
 * Tests
 * ========================================================================= */

static void test_version_lifecycle_and_errors(void) {
    uint32_t maj = 0, min = 0;
    atg_abi_version(&maj, &min);
    C_CHECK(maj == ATG_ABI_VERSION_MAJOR && min == ATG_ABI_VERSION_MINOR);

    atg_graph_t* g = NULL;
    C_CHECK(atg_graph_create(&g) == ATG_OK && g != NULL);

    atg_subgraph_id_t root = ATG_SUBGRAPH_NIL;
    C_CHECK(atg_graph_root_subgraph(g, &root) == ATG_OK && root != ATG_SUBGRAPH_NIL);

    int type_ctx_destroyed = 0;
    atg_type_desc_t i32_desc = {
        .struct_size = sizeof(atg_type_desc_t),
        .size = sizeof(int32_t),
        .align = alignof(int32_t),
        .flags = ATG_TYPE_FLAG_POD,
        .name = "int32",
        .copy_init = NULL,
        .destroy = NULL,
        .equal = NULL,
        .type_ctx = &type_ctx_destroyed,
        .destroy_ctx = destroy_int_type_ctx
    };
    atg_type_id_t i32_type = ATG_TYPE_NIL;
    C_CHECK(atg_type_register(g, &i32_desc, &i32_type) == ATG_OK);

    atg_subgraph_id_t sg = ATG_SUBGRAPH_NIL;
    C_CHECK(atg_subgraph_create(g, root, &sg) == ATG_OK);
    bool valid = false;
    C_CHECK(atg_subgraph_is_valid(g, sg, &valid) == ATG_OK && valid);

    int32_t init = 7;
    atg_attr_id_t input = ATG_ATTR_NIL;
    C_CHECK(atg_attr_create_input(g, sg, i32_type, ATG_COMPARE_BITWISE, &init, &input) == ATG_OK);

    int32_t got = 0;
    C_CHECK(atg_attr_get_value(g, input, i32_type, &got) == ATG_OK && got == 7);

    /* Type mismatch returns ATG_ERR_TYPE_MISMATCH without throwing. */
    C_CHECK(atg_attr_get_value(g, input, i32_type + 99, &got) == ATG_ERR_TYPE_MISMATCH);
    C_CHECK(strlen(atg_last_error_message()) > 0);

    /* Invalidating subgraph kills attribute and reports invalid handle. */
    C_CHECK(atg_subgraph_invalidate(g, sg) == ATG_OK);
    C_CHECK(atg_subgraph_is_valid(g, sg, &valid) == ATG_OK && !valid);
    C_CHECK(atg_attr_get_value(g, input, i32_type, &got) == ATG_ERR_INVALID_HANDLE);

    /* Invalidating graph rejects subsequent operations cleanly. */
    C_CHECK(atg_graph_invalidate(g) == ATG_OK);
    atg_subgraph_id_t sg2 = ATG_SUBGRAPH_NIL;
    C_CHECK(atg_subgraph_create(g, root, &sg2) == ATG_ERR_GRAPH_INVALIDATED);

    atg_graph_destroy(g);
    C_CHECK(type_ctx_destroyed == 1);
}

static void test_plus_zero_vs_minus_zero(void) {
    atg_graph_t* g = NULL;
    C_CHECK(atg_graph_create(&g) == ATG_OK);
    atg_subgraph_id_t root = ATG_SUBGRAPH_NIL;
    C_CHECK(atg_graph_root_subgraph(g, &root) == ATG_OK);

    atg_type_desc_t i32_desc = {
        .struct_size = sizeof(atg_type_desc_t),
        .size = sizeof(int32_t), .align = alignof(int32_t),
        .flags = ATG_TYPE_FLAG_POD, .name = "int32"
    };
    atg_type_desc_t dbl_desc = {
        .struct_size = sizeof(atg_type_desc_t),
        .size = sizeof(double), .align = alignof(double),
        .flags = ATG_TYPE_FLAG_POD, .name = "double",
        .equal = double_equal
    };
    atg_type_id_t i32_type = ATG_TYPE_NIL, dbl_type = ATG_TYPE_NIL;
    C_CHECK(atg_type_register(g, &i32_desc, &i32_type) == ATG_OK);
    C_CHECK(atg_type_register(g, &dbl_desc, &dbl_type) == ATG_OK);

    double pos_zero = +0.0;
    double neg_zero = -0.0;
    C_CHECK(memcmp(&pos_zero, &neg_zero, sizeof(double)) != 0);

    /* Mode 0 (bitwise) & Mode 2 (equatableUnlessPOD, POD): +0.0 -> -0.0 MUST change. */
    int destroyed_total = 0;
    atg_compare_mode_t byte_modes[2] = {ATG_COMPARE_BITWISE, ATG_COMPARE_EQUATABLE_UNLESS_POD};
    for (int m = 0; m < 2; ++m) {
        atg_attr_id_t in_attr = ATG_ATTR_NIL, rule_attr = ATG_ATTR_NIL;
        C_CHECK(atg_attr_create_input(g, root, dbl_type, byte_modes[m], &pos_zero, &in_attr) == ATG_OK);

        int evals = 0;
        counter_rule_ctx_t* rctx = (counter_rule_ctx_t*)malloc(sizeof(counter_rule_ctx_t));
        rctx->input = in_attr; rctx->input_type = dbl_type; rctx->eval_count = &evals; rctx->ctx_destroyed = &destroyed_total;
        atg_rule_desc_t rdesc = {
            .struct_size = sizeof(atg_rule_desc_t),
            .value_type = i32_type, .compare_mode = ATG_COMPARE_BITWISE,
            .eval = double_observer_rule, .rule_ctx = rctx, .destroy_ctx = destroy_counter_rule_ctx
        };
        C_CHECK(atg_attr_create_rule(g, root, &rdesc, &rule_attr) == ATG_OK);

        int32_t out = 0;
        C_CHECK(atg_attr_get_value(g, rule_attr, i32_type, &out) == ATG_OK && out == 1);

        bool changed = false;
        C_CHECK(atg_attr_set_value(g, in_attr, dbl_type, &neg_zero, &changed) == ATG_OK);
        C_CHECK(changed == true);
        C_CHECK(atg_attr_get_value(g, rule_attr, i32_type, &out) == ATG_OK && out == 2);
    }

    /* Mode 3 (equatableAlways): +0.0 -> -0.0 MUST NOT change (uses double_equal). */
    {
        atg_attr_id_t in_attr = ATG_ATTR_NIL, rule_attr = ATG_ATTR_NIL;
        C_CHECK(atg_attr_create_input(g, root, dbl_type, ATG_COMPARE_EQUATABLE_ALWAYS, &pos_zero, &in_attr) == ATG_OK);

        int evals = 0;
        counter_rule_ctx_t* rctx = (counter_rule_ctx_t*)malloc(sizeof(counter_rule_ctx_t));
        rctx->input = in_attr; rctx->input_type = dbl_type; rctx->eval_count = &evals; rctx->ctx_destroyed = &destroyed_total;
        atg_rule_desc_t rdesc = {
            .struct_size = sizeof(atg_rule_desc_t),
            .value_type = i32_type, .compare_mode = ATG_COMPARE_BITWISE,
            .eval = double_observer_rule, .rule_ctx = rctx, .destroy_ctx = destroy_counter_rule_ctx
        };
        C_CHECK(atg_attr_create_rule(g, root, &rdesc, &rule_attr) == ATG_OK);

        int32_t out = 0;
        C_CHECK(atg_attr_get_value(g, rule_attr, i32_type, &out) == ATG_OK && out == 1);

        bool changed = true;
        C_CHECK(atg_attr_set_value(g, in_attr, dbl_type, &neg_zero, &changed) == ATG_OK);
        C_CHECK(changed == false);
        C_CHECK(atg_attr_get_value(g, rule_attr, i32_type, &out) == ATG_OK && out == 1);
    }

    atg_graph_destroy(g);
    C_CHECK(destroyed_total == 3);
}

static void test_equality_differs_from_bytes(void) {
    atg_graph_t* g = NULL;
    C_CHECK(atg_graph_create(&g) == ATG_OK);
    atg_subgraph_id_t root = ATG_SUBGRAPH_NIL;
    C_CHECK(atg_graph_root_subgraph(g, &root) == ATG_OK);

    atg_type_desc_t i32_desc = {
        .struct_size = sizeof(atg_type_desc_t),
        .size = sizeof(int32_t), .align = alignof(int32_t),
        .flags = ATG_TYPE_FLAG_POD, .name = "int32"
    };
    atg_type_desc_t tagged_desc = {
        .struct_size = sizeof(atg_type_desc_t),
        .size = sizeof(tagged_t), .align = alignof(tagged_t),
        .flags = ATG_TYPE_FLAG_POD, .name = "tagged",
        .equal = tagged_equal
    };
    atg_type_id_t i32_type = ATG_TYPE_NIL, tagged_type = ATG_TYPE_NIL;
    C_CHECK(atg_type_register(g, &i32_desc, &i32_type) == ATG_OK);
    C_CHECK(atg_type_register(g, &tagged_desc, &tagged_type) == ATG_OK);

    tagged_t a = {10, 1};
    tagged_t b = {10, 2}; /* equal by ==, different bytes */

    /* Bitwise: different tag triggers change. */
    atg_attr_id_t in_bit = ATG_ATTR_NIL, rule_bit = ATG_ATTR_NIL;
    C_CHECK(atg_attr_create_input(g, root, tagged_type, ATG_COMPARE_BITWISE, &a, &in_bit) == ATG_OK);
    int evals_bit = 0;
    counter_rule_ctx_t* rctx1 = (counter_rule_ctx_t*)malloc(sizeof(counter_rule_ctx_t));
    rctx1->input = in_bit; rctx1->input_type = tagged_type; rctx1->eval_count = &evals_bit; rctx1->ctx_destroyed = NULL;
    atg_rule_desc_t rd1 = {
        .struct_size = sizeof(atg_rule_desc_t),
        .value_type = i32_type, .compare_mode = ATG_COMPARE_BITWISE,
        .eval = tagged_observer_rule, .rule_ctx = rctx1, .destroy_ctx = destroy_counter_rule_ctx
    };
    C_CHECK(atg_attr_create_rule(g, root, &rd1, &rule_bit) == ATG_OK);
    int32_t out = 0;
    C_CHECK(atg_attr_get_value(g, rule_bit, i32_type, &out) == ATG_OK && evals_bit == 1);
    bool changed = false;
    C_CHECK(atg_attr_set_value(g, in_bit, tagged_type, &b, &changed) == ATG_OK && changed == true);
    C_CHECK(atg_attr_get_value(g, rule_bit, i32_type, &out) == ATG_OK && evals_bit == 2);

    /* EquatableAlways: same value, different tag -> cut (no change). */
    atg_attr_id_t in_eq = ATG_ATTR_NIL, rule_eq = ATG_ATTR_NIL;
    C_CHECK(atg_attr_create_input(g, root, tagged_type, ATG_COMPARE_EQUATABLE_ALWAYS, &a, &in_eq) == ATG_OK);
    int evals_eq = 0;
    counter_rule_ctx_t* rctx2 = (counter_rule_ctx_t*)malloc(sizeof(counter_rule_ctx_t));
    rctx2->input = in_eq; rctx2->input_type = tagged_type; rctx2->eval_count = &evals_eq; rctx2->ctx_destroyed = NULL;
    atg_rule_desc_t rd2 = {
        .struct_size = sizeof(atg_rule_desc_t),
        .value_type = i32_type, .compare_mode = ATG_COMPARE_BITWISE,
        .eval = tagged_observer_rule, .rule_ctx = rctx2, .destroy_ctx = destroy_counter_rule_ctx
    };
    C_CHECK(atg_attr_create_rule(g, root, &rd2, &rule_eq) == ATG_OK);
    C_CHECK(atg_attr_get_value(g, rule_eq, i32_type, &out) == ATG_OK && evals_eq == 1);
    changed = true;
    C_CHECK(atg_attr_set_value(g, in_eq, tagged_type, &b, &changed) == ATG_OK && changed == false);
    C_CHECK(atg_attr_get_value(g, rule_eq, i32_type, &out) == ATG_OK && evals_eq == 1);

    atg_graph_destroy(g);
}

static void test_heap_buffer_and_exact_single_destroy(void) {
    g_heap_copies = 0;
    g_heap_destroys = 0;
    g_heap_live = 0;

    atg_graph_t* g = NULL;
    C_CHECK(atg_graph_create(&g) == ATG_OK);
    atg_subgraph_id_t root = ATG_SUBGRAPH_NIL;
    C_CHECK(atg_graph_root_subgraph(g, &root) == ATG_OK);

    atg_type_desc_t i32_desc = {
        .struct_size = sizeof(atg_type_desc_t),
        .size = sizeof(int32_t), .align = alignof(int32_t),
        .flags = ATG_TYPE_FLAG_POD, .name = "int32"
    };
    atg_type_desc_t heap_desc = {
        .struct_size = sizeof(atg_type_desc_t),
        .size = sizeof(heap_buf_t), .align = alignof(heap_buf_t),
        .flags = ATG_TYPE_FLAG_NONE, /* non-POD */
        .name = "heap_buf",
        .copy_init = heap_buf_copy_init,
        .destroy = heap_buf_destroy,
        .equal = heap_buf_equal
    };
    atg_type_id_t i32_type = ATG_TYPE_NIL, heap_type = ATG_TYPE_NIL;
    C_CHECK(atg_type_register(g, &i32_desc, &i32_type) == ATG_OK);
    C_CHECK(atg_type_register(g, &heap_desc, &heap_type) == ATG_OK);

    heap_buf_t buf1 = heap_buf_make("atomic-graph");
    heap_buf_t buf2 = heap_buf_make("atomic-graph"); /* same content, distinct heap pointer */
    C_CHECK(buf1.data != buf2.data);

    /* Non-POD with equatableUnlessPOD (2): same content in another buffer -> NO change. */
    atg_attr_id_t in_eq = ATG_ATTR_NIL, rule_eq = ATG_ATTR_NIL;
    C_CHECK(atg_attr_create_input(g, root, heap_type, ATG_COMPARE_EQUATABLE_UNLESS_POD, &buf1, &in_eq) == ATG_OK);
    int evals_eq = 0;
    counter_rule_ctx_t* rctx1 = (counter_rule_ctx_t*)malloc(sizeof(counter_rule_ctx_t));
    rctx1->input = in_eq; rctx1->input_type = heap_type; rctx1->eval_count = &evals_eq; rctx1->ctx_destroyed = NULL;
    atg_rule_desc_t rd1 = {
        .struct_size = sizeof(atg_rule_desc_t),
        .value_type = i32_type, .compare_mode = ATG_COMPARE_BITWISE,
        .eval = heap_observer_rule, .rule_ctx = rctx1, .destroy_ctx = destroy_counter_rule_ctx
    };
    C_CHECK(atg_attr_create_rule(g, root, &rd1, &rule_eq) == ATG_OK);
    int32_t out = 0;
    C_CHECK(atg_attr_get_value(g, rule_eq, i32_type, &out) == ATG_OK && evals_eq == 1);
    bool changed = true;
    C_CHECK(atg_attr_set_value(g, in_eq, heap_type, &buf2, &changed) == ATG_OK && changed == false);
    C_CHECK(atg_attr_get_value(g, rule_eq, i32_type, &out) == ATG_OK && evals_eq == 1);

    /* Non-POD with bitwise (0): distinct heap pointers -> MUST change. */
    atg_attr_id_t in_bit = ATG_ATTR_NIL, rule_bit = ATG_ATTR_NIL;
    C_CHECK(atg_attr_create_input(g, root, heap_type, ATG_COMPARE_BITWISE, &buf1, &in_bit) == ATG_OK);
    int evals_bit = 0;
    counter_rule_ctx_t* rctx2 = (counter_rule_ctx_t*)malloc(sizeof(counter_rule_ctx_t));
    rctx2->input = in_bit; rctx2->input_type = heap_type; rctx2->eval_count = &evals_bit; rctx2->ctx_destroyed = NULL;
    atg_rule_desc_t rd2 = {
        .struct_size = sizeof(atg_rule_desc_t),
        .value_type = i32_type, .compare_mode = ATG_COMPARE_BITWISE,
        .eval = heap_observer_rule, .rule_ctx = rctx2, .destroy_ctx = destroy_counter_rule_ctx
    };
    C_CHECK(atg_attr_create_rule(g, root, &rd2, &rule_bit) == ATG_OK);
    C_CHECK(atg_attr_get_value(g, rule_bit, i32_type, &out) == ATG_OK && evals_bit == 1);
    changed = false;
    C_CHECK(atg_attr_set_value(g, in_bit, heap_type, &buf2, &changed) == ATG_OK && changed == true);
    C_CHECK(atg_attr_get_value(g, rule_bit, i32_type, &out) == ATG_OK && evals_bit == 2);

    /* Read out a copy via atg_attr_get_value and verify caller owns and destroys it once. */
    heap_buf_t read_copy;
    C_CHECK(atg_attr_get_value(g, in_eq, heap_type, &read_copy) == ATG_OK);
    C_CHECK(strcmp(read_copy.data, "atomic-graph") == 0);
    heap_buf_destroy(&read_copy, NULL);

    heap_buf_destroy(&buf1, NULL);
    heap_buf_destroy(&buf2, NULL);
    atg_graph_destroy(g);

    /* Every single copied value must have been destroyed exactly once. */
    C_CHECK(g_heap_copies > 0);
    C_CHECK(g_heap_destroys == g_heap_copies);
    C_CHECK(g_heap_live == 0);
}

static void test_resumable_100k_cold_chain(void) {
    g_resumable_ctx_live = 0;
    atg_graph_t* g = NULL;
    C_CHECK(atg_graph_create(&g) == ATG_OK);
    atg_subgraph_id_t root = ATG_SUBGRAPH_NIL;
    C_CHECK(atg_graph_root_subgraph(g, &root) == ATG_OK);

    atg_type_desc_t i64_desc = {
        .struct_size = sizeof(atg_type_desc_t),
        .size = sizeof(int64_t), .align = alignof(int64_t),
        .flags = ATG_TYPE_FLAG_POD, .name = "int64"
    };
    atg_type_id_t i64_type = ATG_TYPE_NIL;
    C_CHECK(atg_type_register(g, &i64_desc, &i64_type) == ATG_OK);

    const int64_t depth = 100000;
    int64_t start = 1;
    atg_attr_id_t src = ATG_ATTR_NIL;
    C_CHECK(atg_attr_create_input(g, root, i64_type, ATG_COMPARE_BITWISE, &start, &src) == ATG_OK);

    atg_attr_id_t cur = src;
    for (int64_t i = 0; i < depth; ++i) {
        inc_resumable_ctx_t* ctx = (inc_resumable_ctx_t*)malloc(sizeof(inc_resumable_ctx_t));
        C_CHECK(ctx != NULL);
        ctx->source = cur;
        ctx->i64_type = i64_type;
        g_resumable_ctx_live++;

        atg_resumable_rule_desc_t rdesc = {
            .struct_size = sizeof(atg_resumable_rule_desc_t),
            .value_type = i64_type,
            .compare_mode = ATG_COMPARE_BITWISE,
            .resume = inc_resumable_step,
            .rule_ctx = ctx,
            .destroy_ctx = destroy_inc_resumable_ctx
        };
        atg_attr_id_t next = ATG_ATTR_NIL;
        C_CHECK(atg_attr_create_resumable_rule(g, root, &rdesc, &next) == ATG_OK);
        cur = next;
    }

    int64_t cold_result = 0;
    C_CHECK(atg_attr_get_value(g, cur, i64_type, &cold_result) == ATG_OK);
    C_CHECK(cold_result == depth + 1);

    int64_t updated = 42;
    bool changed = false;
    C_CHECK(atg_attr_set_value(g, src, i64_type, &updated, &changed) == ATG_OK && changed);

    int64_t hot_result = 0;
    C_CHECK(atg_attr_get_value(g, cur, i64_type, &hot_result) == ATG_OK);
    C_CHECK(hot_result == depth + 42);

    atg_graph_destroy(g);
    C_CHECK(g_resumable_ctx_live == 0);
}

int main(void) {
    test_version_lifecycle_and_errors();
    test_plus_zero_vs_minus_zero();
    test_equality_differs_from_bytes();
    test_heap_buffer_and_exact_single_destroy();
    test_small_and_overaligned_value_lifetimes();
    test_resumable_100k_cold_chain();
    return 0;
}
