#include "atomicgraph/atg_c.h"
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

/* The values that a rule gives with the C ABI are those of the attribute from then on. */

#define C_CHECK(cond)                                                          \
    do {                                                                       \
        if (!(cond)) {                                                         \
            fprintf(stderr, "%s:%d: CHECK FAILED: %s (last_err=%s)\n",         \
                    __FILE__, __LINE__, #cond, atg_last_error_message());      \
            exit(EXIT_FAILURE);                                                \
        }                                                                      \
    } while (0)

typedef struct rule_t {
    atg_type_id_t type;
    atg_attr_id_t input;
    int32_t between, runs;
    bool silent; /* It gives nothing once it has a value. */
} rule_t;

static void expect(atg_eval_ctx_t* ctx, atg_type_id_t type, bool given, int32_t value) {
    int32_t got = 0;
    bool has = !given;
    C_CHECK(atg_eval_get_output(ctx, type, &got, &has) == ATG_OK && has == given && (!given || got == value));
    if (!given) return;
    C_CHECK(atg_eval_get_previous(ctx, type, &got, &has) == ATG_OK && has && got == value);
}

static void eval(atg_eval_ctx_t* ctx, void* raw) {
    rule_t* rule = (rule_t*)raw;
    int32_t value = 0, last = 7;
    ++rule->runs;
    C_CHECK(atg_eval_read(ctx, rule->input, rule->type, &value) == ATG_OK);
    expect(ctx, rule->type, false, 0);
    if (rule->silent) return;
    C_CHECK(atg_eval_set_output(ctx, &value) == ATG_OK);
    expect(ctx, rule->type, true, value);
    C_CHECK(atg_eval_move_output(ctx, &last) == ATG_OK);
    expect(ctx, rule->type, true, 7);
}

static void copy(atg_eval_ctx_t* ctx, void* raw) {
    rule_t* rule = (rule_t*)raw;
    int32_t value = 0;
    ++rule->runs;
    C_CHECK(atg_eval_read(ctx, rule->input, rule->type, &value) == ATG_OK);
    C_CHECK(atg_eval_set_output(ctx, &value) == ATG_OK);
}

static atg_attr_id_t make(atg_graph_t* g, atg_subgraph_id_t root, atg_rule_eval_fn run, rule_t* rule) {
    atg_attr_id_t id = ATG_ATTR_NIL;
    atg_rule_desc_t desc = {.struct_size = sizeof(atg_rule_desc_t), .value_type = rule->type,
                            .compare_mode = ATG_COMPARE_BITWISE, .eval = run, .rule_ctx = rule};
    C_CHECK(atg_attr_create_rule(g, root, &desc, &id) == ATG_OK);
    return id;
}

int main(void) {
    atg_graph_t* g = NULL;
    atg_subgraph_id_t root = ATG_SUBGRAPH_NIL;
    C_CHECK(atg_graph_create(&g) == ATG_OK && atg_graph_root_subgraph(g, &root) == ATG_OK);
    atg_type_desc_t int_desc = {.struct_size = sizeof(atg_type_desc_t), .size = 4, .align = 4,
                                .flags = ATG_TYPE_FLAG_POD, .name = "int"};
    atg_type_id_t type = ATG_TYPE_NIL;
    C_CHECK(atg_type_register(g, &int_desc, &type) == ATG_OK);
    int32_t value = 1;
    atg_attr_id_t input = ATG_ATTR_NIL;
    C_CHECK(atg_attr_create_input(g, root, type, ATG_COMPARE_BITWISE, &value, &input) == ATG_OK);

    rule_t gives = {.type = type, .input = input};
    const atg_attr_id_t given = make(g, root, eval, &gives);
    rule_t reads = {.type = type, .input = given};
    const atg_attr_id_t reader = make(g, root, copy, &reads);
    C_CHECK(atg_attr_get_value(g, reader, type, &value) == ATG_OK && value == 7 && reads.runs == 1);

    /* It goes from 7 to 2 and back: who reads it runs again. From 7 to 7 it does not. */
    value = 2;
    C_CHECK(atg_attr_set_value(g, input, type, &value, NULL) == ATG_OK);
    C_CHECK(atg_attr_get_value(g, reader, type, &value) == ATG_OK && value == 7 && gives.runs == 2 && reads.runs == 2);
    value = 7;
    C_CHECK(atg_attr_set_value(g, input, type, &value, NULL) == ATG_OK);
    C_CHECK(atg_attr_get_value(g, reader, type, &value) == ATG_OK && value == 7 && gives.runs == 3 && reads.runs == 2);

    /* One that gives nothing keeps what there was. */
    gives.silent = true;
    value = 3;
    C_CHECK(atg_attr_set_value(g, input, type, &value, NULL) == ATG_OK);
    C_CHECK(atg_attr_get_value(g, reader, type, &value) == ATG_OK && value == 7 && gives.runs == 4 && reads.runs == 2);
    atg_graph_destroy(g);
    return 0;
}
