#include "atomicgraph/atg_c.h"
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

/* atg_attr_get_input_value: what an attribute hands out reads for it when its rule no longer runs. */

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
    int32_t runs;
} rule_t;

static void eval(atg_eval_ctx_t* ctx, void* raw) {
    rule_t* rule = (rule_t*)raw;
    int32_t value = 0;
    ++rule->runs;
    C_CHECK(atg_eval_read(ctx, rule->input, rule->type, &value) == ATG_OK);
    C_CHECK(atg_eval_set_output(ctx, &value) == ATG_OK);
}

static void write(atg_graph_t* g, atg_attr_id_t input, atg_type_id_t type, int32_t value) {
    C_CHECK(atg_attr_set_value(g, input, type, &value, NULL) == ATG_OK);
}

int main(void) {
    atg_graph_t* g = NULL;
    atg_subgraph_id_t root = ATG_SUBGRAPH_NIL;
    atg_type_id_t type = 0, other = 0;
    C_CHECK(atg_graph_create(&g) == ATG_OK);
    C_CHECK(atg_graph_root_subgraph(g, &root) == ATG_OK);
    atg_type_desc_t desc = {.struct_size = sizeof desc, .size = sizeof(int32_t), .align = _Alignof(int32_t),
                            .flags = ATG_TYPE_FLAG_POD, .name = "int32"};
    C_CHECK(atg_type_register(g, &desc, &type) == ATG_OK);
    desc.name = "another";
    C_CHECK(atg_type_register(g, &desc, &other) == ATG_OK);

    const int32_t one = 1;
    atg_attr_id_t a = 0, b = 0, r = 0, view = 0;
    C_CHECK(atg_attr_create_input(g, root, type, ATG_COMPARE_EQUATABLE_UNLESS_POD, &one, &a) == ATG_OK);
    C_CHECK(atg_attr_create_input(g, root, type, ATG_COMPARE_EQUATABLE_UNLESS_POD, &one, &b) == ATG_OK);
    rule_t rule = {.type = type, .input = a};
    atg_rule_desc_t made = {.struct_size = sizeof made, .value_type = type, .eval = eval, .rule_ctx = &rule};
    C_CHECK(atg_attr_create_rule(g, root, &made, &r) == ATG_OK);

    int32_t value = 0;
    bool changed = true;
    C_CHECK(atg_attr_get_value(g, r, type, &value) == ATG_OK && value == 1);
    C_CHECK(atg_attr_get_input_value(g, r, b, type, &value, &changed) == ATG_OK && value == 1 && !changed);
    write(g, b, type, 2);
    C_CHECK(atg_attr_get_input_value(g, r, b, type, &value, &changed) == ATG_OK && value == 2 && changed);
    C_CHECK(atg_attr_get_value(g, r, type, &value) == ATG_OK && value == 1 && rule.runs == 2);
    C_CHECK(atg_attr_get_input_value(g, r, b, type, &value, NULL) == ATG_OK && value == 2);

    C_CHECK(atg_attr_get_input_value(g, r, b, other, &value, NULL) == ATG_ERR_TYPE_MISMATCH);
    C_CHECK(atg_attr_get_input_value(g, r, b, type, NULL, NULL) == ATG_ERR_INVALID_ARG);
    C_CHECK(atg_attr_get_input_value(NULL, r, b, type, &value, NULL) == ATG_ERR_INVALID_ARG);
    C_CHECK(atg_attr_get_input_value(g, ATG_ATTR_NIL, b, type, &value, NULL) == ATG_ERR_INVALID_HANDLE);
    C_CHECK(atg_attr_get_input_value(g, r, ATG_ATTR_NIL, type, &value, NULL) == ATG_ERR_INVALID_HANDLE);
    C_CHECK(atg_attr_get_input_value(g, r, r, type, &value, NULL) == ATG_ERR_CYCLE);
    C_CHECK(atg_attr_create_indirect(g, root, a, sizeof(int32_t), &view) == ATG_OK);
    C_CHECK(atg_attr_get_input_value(g, view, b, type, &value, NULL) != ATG_OK);
    C_CHECK(atg_attr_get_input_value(g, r, view, type, &value, NULL) == ATG_OK && value == 1);

    C_CHECK(atg_graph_invalidate(g) == ATG_OK);
    C_CHECK(atg_attr_get_input_value(g, r, b, type, &value, NULL) == ATG_ERR_GRAPH_INVALIDATED);
    atg_graph_destroy(g);
    puts("c_abi_input_value ok");
    return 0;
}
