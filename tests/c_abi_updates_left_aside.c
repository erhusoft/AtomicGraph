#include "atomicgraph/atg_c.h"
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

/* Cancelling without the context of a rule, and reading in the place of one (ABI 1.11). */

#define C_CHECK(cond)                                                          \
    do {                                                                       \
        if (!(cond)) {                                                         \
            fprintf(stderr, "%s:%d: CHECK FAILED: %s (last_err=%s)\n",         \
                    __FILE__, __LINE__, #cond, atg_last_error_message());      \
            exit(EXIT_FAILURE);                                                \
        }                                                                      \
    } while (0)

typedef struct fixture {
    atg_graph_t* graph;
    atg_type_id_t type;
    atg_attr_id_t input, other, rule;
    int32_t runs, calls;
    bool cancels;
} fixture;

static int32_t value_of(const fixture* f, atg_attr_id_t attr) {
    int32_t value = 0;
    C_CHECK(atg_attr_get_value(f->graph, attr, f->type, &value) == ATG_OK);
    return value;
}

static bool is_dirty(const fixture* f, atg_attr_id_t attr) {
    uint8_t state = 0;
    C_CHECK(atg_attr_get_value_state(f->graph, attr, &state) == ATG_OK);
    return state & ATG_VALUE_STATE_DIRTY;
}

static void eval(atg_eval_ctx_t* ctx, void* raw) {
    fixture* f = raw;
    int32_t value = 0;
    bool cancelled = true;
    ++f->runs;
    C_CHECK(atg_eval_read(ctx, f->input, f->type, &value) == ATG_OK);
    if (f->cancels) {
        atg_update_token_t token;
        C_CHECK(atg_graph_clear_update(f->graph, &token) == ATG_OK);
        C_CHECK(atg_graph_cancel_update(f->graph) == ATG_OK);
        C_CHECK(atg_graph_set_update(f->graph, token) == ATG_OK);
    }
    C_CHECK(atg_graph_update_was_cancelled(f->graph, &cancelled) == ATG_OK && cancelled == f->cancels);
    C_CHECK(atg_eval_was_cancelled(ctx, &cancelled) == ATG_OK && cancelled == f->cancels);
    C_CHECK(atg_eval_set_output(ctx, &value) == ATG_OK);
}

static void in_place(atg_eval_ctx_t* ctx, void* raw) {
    fixture* f = raw;
    int32_t value = 0;
    atg_attr_id_t self = 0;
    bool has_value = true;
    ++f->calls;
    C_CHECK(atg_eval_self(ctx, &self) == ATG_OK && self == f->rule);
    C_CHECK(atg_eval_read(ctx, f->other, f->type, &value) == ATG_OK && value == 10);
    C_CHECK(atg_eval_set_output(ctx, &value) == ATG_ERR_INVALID_ARG);
    C_CHECK(atg_eval_move_output(ctx, &value) == ATG_ERR_INVALID_ARG);
    C_CHECK(atg_eval_get_previous(ctx, f->type, &value, &has_value) == ATG_OK && has_value && value == 2);
}

int main(void) {
    fixture f = {0};
    atg_subgraph_id_t root = 0, child = 0;
    int32_t one = 1, ten = 10, two = 2;
    bool cancelled = false;
    size_t count = 9;
    C_CHECK(atg_graph_create(&f.graph) == ATG_OK);
    C_CHECK(atg_graph_root_subgraph(f.graph, &root) == ATG_OK);
    const atg_type_desc_t type = {.struct_size = sizeof type, .size = 4, .align = 4, .flags = ATG_TYPE_FLAG_POD, .name = "int"};
    C_CHECK(atg_type_register(f.graph, &type, &f.type) == ATG_OK);
    C_CHECK(atg_attr_create_input(f.graph, root, f.type, ATG_COMPARE_BITWISE, &one, &f.input) == ATG_OK);
    C_CHECK(atg_attr_create_input(f.graph, root, f.type, ATG_COMPARE_BITWISE, &ten, &f.other) == ATG_OK);
    const atg_rule_desc_t desc = {.struct_size = sizeof desc, .value_type = f.type,
        .compare_mode = ATG_COMPARE_BITWISE, .eval = eval, .rule_ctx = &f};
    C_CHECK(atg_attr_create_rule(f.graph, root, &desc, &f.rule) == ATG_OK);

    /* Nothing is under way. */
    C_CHECK(atg_graph_cancel_update(NULL) == ATG_ERR_INVALID_ARG);
    C_CHECK(atg_graph_cancel_update(f.graph) != ATG_OK);
    C_CHECK(atg_graph_update_was_cancelled(f.graph, NULL) == ATG_ERR_INVALID_ARG);
    C_CHECK(atg_graph_update_was_cancelled(f.graph, &cancelled) != ATG_OK);

    C_CHECK(value_of(&f, f.rule) == 1 && !is_dirty(&f, f.rule));
    f.cancels = true;
    C_CHECK(atg_attr_set_value(f.graph, f.input, f.type, &two, NULL) == ATG_OK);
    C_CHECK(value_of(&f, f.rule) == 2 && is_dirty(&f, f.rule));
    f.cancels = false;
    C_CHECK(value_of(&f, f.rule) == 2 && !is_dirty(&f, f.rule) && f.runs == 3);

    /* What is read in its place is an input until it runs, or once more if it had already run with it. */
    C_CHECK(atg_attr_with_evaluation(f.graph, f.rule, NULL, &f) == ATG_ERR_INVALID_ARG);
    C_CHECK(atg_attr_with_evaluation(f.graph, ATG_ATTR_NIL, in_place, &f) == ATG_ERR_INVALID_HANDLE);
    C_CHECK(atg_attr_with_evaluation(f.graph, f.rule, in_place, &f) == ATG_OK && f.calls == 1);
    C_CHECK(!is_dirty(&f, f.rule));
    C_CHECK(atg_attr_set_value(f.graph, f.other, f.type, &one, NULL) == ATG_OK && is_dirty(&f, f.rule));
    C_CHECK(value_of(&f, f.rule) == 2 && f.runs == 4);
    C_CHECK(atg_attr_set_value(f.graph, f.other, f.type, &two, NULL) == ATG_OK);
    C_CHECK(value_of(&f, f.rule) == 2);
    C_CHECK(atg_attr_set_value(f.graph, f.other, f.type, &ten, NULL) == ATG_OK && !is_dirty(&f, f.rule));

    /* Subgraphs that have themselves, and one that has ended. */
    C_CHECK(atg_subgraph_create(f.graph, root, &child) == ATG_OK);
    C_CHECK(atg_subgraph_add_child(f.graph, child, child, 0) == ATG_OK);
    C_CHECK(atg_subgraph_add_child(f.graph, child, child, 0) != ATG_OK);
    C_CHECK(atg_subgraph_add_child(f.graph, child, root, 0) != ATG_OK);
    C_CHECK(atg_subgraph_parent_count(f.graph, child, &count) == ATG_OK && count == 1);
    C_CHECK(atg_subgraph_invalidate(f.graph, child) == ATG_OK);
    C_CHECK(atg_subgraph_parent_count(f.graph, child, &count) == ATG_OK && count == 0);
    C_CHECK(atg_subgraph_add_child(f.graph, root, child, 0) == ATG_OK);
    C_CHECK(atg_subgraph_child_count(f.graph, root, &count) == ATG_OK && count == 0);
    atg_graph_destroy(f.graph);
    return 0;
}
