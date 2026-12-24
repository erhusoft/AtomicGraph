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

/* Its own equality ignores `tag`, so bytes and equality can be told apart. */
typedef struct tagged_t { int32_t value; int32_t tag; } tagged_t;

static bool tagged_equal(const void* lhs, const void* rhs, void* ctx) {
    (void)ctx;
    return ((const tagged_t*)lhs)->value == ((const tagged_t*)rhs)->value;
}

static bool write_tagged(atg_graph_t* g, atg_attr_id_t attr, atg_type_id_t type, int32_t tag) {
    tagged_t next = {10, tag};
    bool changed = false;
    C_CHECK(atg_attr_set_value(g, attr, type, &next, &changed) == ATG_OK);
    return changed;
}

/* With `equal_in_mode` the type decides in every mode. It counts the times, and in the last mode nothing is equal. */
static int asked[4];
static bool tagged_equal_in_mode(const void* lhs, const void* rhs, atg_compare_mode_t mode, void* ctx) {
    ++asked[mode];
    return mode != ATG_COMPARE_EQUATABLE_ALWAYS && tagged_equal(lhs, rhs, ctx);
}

static void check_equal_in_mode(atg_graph_t* g, atg_subgraph_id_t root, uint32_t struct_size) {
    const bool is_known = struct_size == sizeof(atg_type_desc_t);
    atg_type_desc_t desc = {
        .struct_size = struct_size,
        .size = sizeof(tagged_t), .align = alignof(tagged_t),
        .flags = ATG_TYPE_FLAG_POD, .equal_in_mode = tagged_equal_in_mode
    };
    atg_type_id_t type = ATG_TYPE_NIL;
    C_CHECK(atg_type_register(g, &desc, &type) == ATG_OK);
    for (int mode = 0; mode < 4; ++mode) {
        const bool is_last = mode == ATG_COMPARE_EQUATABLE_ALWAYS;
        tagged_t value = {10, 1};
        atg_attr_id_t input = ATG_ATTR_NIL;
        C_CHECK(atg_attr_create_input(g, root, type, (atg_compare_mode_t)mode, &value, &input) == ATG_OK);
        asked[mode] = 0;
        /* The bytes are enough for a plain value, except where an `==` decides. */
        C_CHECK(write_tagged(g, input, type, 1) == (is_known && is_last));
        C_CHECK(asked[mode] == (is_known && is_last ? 1 : 0));
        C_CHECK(write_tagged(g, input, type, 2) == (!is_known || is_last));
        C_CHECK(asked[mode] == (!is_known ? 0 : is_last ? 2 : 1));
    }
}

typedef struct probe_t {
    atg_attr_id_t a, b;
    atg_type_id_t type;
    bool a_changed, b_changed, any_but_a, any_but_b, any;
} probe_t;

static void probe_eval(atg_eval_ctx_t* ctx, void* raw) {
    probe_t* p = (probe_t*)raw;
    int32_t a = 0, b = 0;
    C_CHECK(atg_eval_read_changed(ctx, p->a, p->type, &a, &p->a_changed) == ATG_OK);
    C_CHECK(atg_eval_read_changed(ctx, p->b, p->type, &b, &p->b_changed) == ATG_OK);
    C_CHECK(atg_eval_any_inputs_changed(ctx, &p->a, 1, &p->any_but_a) == ATG_OK);
    C_CHECK(atg_eval_any_inputs_changed(ctx, &p->b, 1, &p->any_but_b) == ATG_OK);
    C_CHECK(atg_eval_any_inputs_changed(ctx, NULL, 0, &p->any) == ATG_OK);
    int32_t out = a + b;
    C_CHECK(atg_eval_set_output(ctx, &out) == ATG_OK);
}

int main(void) {
    atg_graph_t* g = NULL;
    C_CHECK(atg_graph_create(&g) == ATG_OK);
    atg_subgraph_id_t root = ATG_SUBGRAPH_NIL;
    C_CHECK(atg_graph_root_subgraph(g, &root) == ATG_OK);

    /* A type published by its first comparison: that one is bytewise, the later ones use equality. */
    atg_type_desc_t desc = {
        .struct_size = sizeof(atg_type_desc_t),
        .size = sizeof(tagged_t), .align = alignof(tagged_t),
        .flags = ATG_TYPE_FLAG_POD | ATG_TYPE_FLAG_PUBLISH_AFTER_FIRST_COMPARE, .name = "tagged",
        .equal = tagged_equal
    };
    atg_type_id_t tagged = ATG_TYPE_NIL;
    C_CHECK(atg_type_register(g, &desc, &tagged) == ATG_OK);
    tagged_t initial = {10, 1};
    atg_attr_id_t always = ATG_ATTR_NIL, bitwise = ATG_ATTR_NIL;
    C_CHECK(atg_attr_create_input(g, root, tagged, ATG_COMPARE_EQUATABLE_ALWAYS, &initial, &always) == ATG_OK);
    C_CHECK(atg_attr_create_input(g, root, tagged, ATG_COMPARE_BITWISE, &initial, &bitwise) == ATG_OK);
    /* Each comparison mode has its own first comparison. */
    C_CHECK(write_tagged(g, bitwise, tagged, 2) == true);
    C_CHECK(write_tagged(g, always, tagged, 2) == true);
    C_CHECK(write_tagged(g, always, tagged, 3) == false);
    C_CHECK(write_tagged(g, bitwise, tagged, 3) == true);

    check_equal_in_mode(g, root, sizeof(atg_type_desc_t));
    /* A descriptor of the version before does not have it. */
    check_equal_in_mode(g, root, offsetof(atg_type_desc_t, equal_in_mode));

    atg_type_desc_t int_desc = {
        .struct_size = sizeof(atg_type_desc_t),
        .size = sizeof(int32_t), .align = alignof(int32_t),
        .flags = ATG_TYPE_FLAG_POD, .name = "int32"
    };
    probe_t probe = {0};
    C_CHECK(atg_type_register(g, &int_desc, &probe.type) == ATG_OK);
    int32_t one = 1, two = 2, three = 3, four = 4;
    C_CHECK(atg_attr_create_input(g, root, probe.type, ATG_COMPARE_BITWISE, &one, &probe.a) == ATG_OK);
    C_CHECK(atg_attr_create_input(g, root, probe.type, ATG_COMPARE_BITWISE, &two, &probe.b) == ATG_OK);
    atg_rule_desc_t rule = {
        .struct_size = sizeof(atg_rule_desc_t),
        .value_type = probe.type, .compare_mode = ATG_COMPARE_BITWISE,
        .eval = probe_eval, .rule_ctx = &probe
    };
    atg_attr_id_t sum = ATG_ATTR_NIL;
    C_CHECK(atg_attr_create_rule(g, root, &rule, &sum) == ATG_OK);

    int32_t value = 0;
    C_CHECK(atg_attr_get_value(g, sum, probe.type, &value) == ATG_OK && value == 3);
    C_CHECK(probe.a_changed && probe.b_changed && probe.any);

    bool changed = false;
    C_CHECK(atg_attr_set_value(g, probe.b, probe.type, &three, &changed) == ATG_OK);
    C_CHECK(atg_attr_get_value(g, sum, probe.type, &value) == ATG_OK && value == 4);
    C_CHECK(!probe.a_changed && probe.b_changed);
    C_CHECK(probe.any_but_a && !probe.any_but_b && probe.any);

    C_CHECK(atg_attr_set_value(g, probe.a, probe.type, &four, &changed) == ATG_OK);
    C_CHECK(atg_attr_get_value(g, sum, probe.type, &value) == ATG_OK && value == 7);
    C_CHECK(probe.a_changed && !probe.b_changed);
    C_CHECK(!probe.any_but_a && probe.any_but_b);

    /* The context of a rule is found by its attribute, for as long as it lives. */
    void* context = &probe;
    C_CHECK(atg_attr_get_rule_ctx(g, probe.a, &context) == ATG_OK && context == NULL);
    C_CHECK(atg_attr_get_rule_ctx(g, sum, &context) == ATG_OK && context == &probe);
    atg_subgraph_id_t child = ATG_SUBGRAPH_NIL;
    atg_attr_id_t dead = ATG_ATTR_NIL;
    C_CHECK(atg_subgraph_create(g, root, &child) == ATG_OK);
    C_CHECK(atg_attr_create_rule(g, child, &rule, &dead) == ATG_OK);
    C_CHECK(atg_attr_get_rule_ctx(g, dead, &context) == ATG_OK && context == &probe);
    C_CHECK(atg_subgraph_invalidate(g, child) == ATG_OK);
    C_CHECK(atg_attr_get_rule_ctx(g, dead, &context) == ATG_OK && context == NULL);
    C_CHECK(atg_attr_get_rule_ctx(g, sum, NULL) == ATG_ERR_INVALID_ARG);

    bool out = false;
    C_CHECK(atg_eval_any_inputs_changed(NULL, NULL, 0, &out) != ATG_OK);

    atg_graph_destroy(g);
    puts("c_abi_adapter_support ok");
    return 0;
}
