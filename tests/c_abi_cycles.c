#include "atomicgraph/atg_c.h"
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* What the C ABI adds to a cycle: a first value for who needs itself, and the output that a rule has already given. */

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
    atg_attr_id_t other;
    int32_t first, runs, asked;
    bool early; /* Gives `first` before it reads. */
} rule_t;

static void eval(atg_eval_ctx_t* ctx, void* raw) {
    rule_t* rule = (rule_t*)raw;
    int32_t value = 0;
    ++rule->runs;
    if (rule->early) C_CHECK(atg_eval_set_output(ctx, &rule->first) == ATG_OK);
    if (atg_eval_read(ctx, rule->other, rule->type, &value) != ATG_OK) return;
    ++value;
    C_CHECK(atg_eval_set_output(ctx, &value) == ATG_OK);
}

static bool give_first(void* raw, void* out) {
    rule_t* rule = (rule_t*)raw;
    ++rule->asked;
    if (!rule->first) return false;
    memcpy(out, &rule->first, sizeof rule->first);
    return true;
}

static void make(atg_graph_t* g, atg_subgraph_id_t root, rule_t* p, rule_t* q, bool old, atg_attr_id_t ids[2]) {
    rule_t* rules[2] = {p, q};
    for (int i = 0; i < 2; ++i) {
        atg_rule_desc_t desc = {
            .struct_size = old ? offsetof(atg_rule_desc_t, initial_in_cycle) : sizeof(atg_rule_desc_t),
            .value_type = rules[i]->type,
            .compare_mode = ATG_COMPARE_BITWISE,
            .eval = eval,
            .rule_ctx = rules[i],
            .initial_in_cycle = give_first};
        C_CHECK(atg_attr_create_rule(g, root, &desc, &ids[i]) == ATG_OK);
    }
    p->other = ids[1];
    q->other = ids[0];
}

int main(void) {
    atg_graph_t* g = NULL;
    atg_subgraph_id_t root = ATG_SUBGRAPH_NIL;
    C_CHECK(atg_graph_create(&g) == ATG_OK && atg_graph_root_subgraph(g, &root) == ATG_OK);
    atg_type_desc_t int_desc = {.struct_size = sizeof(atg_type_desc_t), .size = 4, .align = 4,
                                .flags = ATG_TYPE_FLAG_POD, .name = "int"};
    atg_type_id_t type = ATG_TYPE_NIL;
    C_CHECK(atg_type_register(g, &int_desc, &type) == ATG_OK);
    atg_attr_id_t ids[2];
    int32_t value = 0;

    /* The one that is needed twice goes on with its first value, and does not run again. */
    rule_t p = {.type = type, .first = 7}, q = {.type = type, .first = 70};
    make(g, root, &p, &q, false, ids);
    C_CHECK(atg_attr_get_value(g, ids[0], type, &value) == ATG_OK && value == 9);
    C_CHECK(p.runs == 1 && q.runs == 1 && p.asked == 1 && q.asked == 0);

    /* One that has given its output needs nothing else. */
    rule_t early = {.type = type, .first = 3, .early = true}, late = {.type = type, .first = 70};
    make(g, root, &early, &late, false, ids);
    C_CHECK(atg_attr_get_value(g, ids[0], type, &value) == ATG_OK && value == 5);
    C_CHECK(early.runs == 1 && late.runs == 1 && early.asked == 0 && late.asked == 0);

    /* Without a first value they run again, up to three times. */
    rule_t none = {.type = type}, neither = {.type = type};
    make(g, root, &none, &neither, false, ids);
    C_CHECK(atg_attr_get_value(g, ids[0], type, &value) != ATG_OK);
    C_CHECK(none.runs == 3 && neither.runs == 3 && none.asked == 3);

    /* A descriptor of the previous version has no such function. */
    rule_t before = {.type = type, .first = 7}, too = {.type = type, .first = 70};
    make(g, root, &before, &too, true, ids);
    C_CHECK(atg_attr_get_value(g, ids[0], type, &value) != ATG_OK);
    C_CHECK(before.asked == 0 && too.asked == 0);
    atg_rule_desc_t desc = {.struct_size = offsetof(atg_rule_desc_t, initial_value), .value_type = type, .eval = eval};
    C_CHECK(atg_attr_create_rule(g, root, &desc, ids) == ATG_ERR_INVALID_ARG);

    atg_graph_destroy(g);
    puts("c_abi_cycles ok");
    return 0;
}
