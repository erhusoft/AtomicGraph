// SPDX-License-Identifier: Apache-2.0
#include "atomicgraph/atg_c.h"
#include <stdalign.h>
#include <stdio.h>
#include <stdlib.h>

#define CHECK(cond) \
    do { \
        if (!(cond)) { \
            fprintf(stderr, "%s:%d: CHECK FAILED: %s (last_err=%s)\n", __FILE__, __LINE__, #cond, \
                    atg_last_error_message()); \
            exit(EXIT_FAILURE); \
        } \
    } while (0)

typedef struct fixture {
    atg_graph_t* graph;
    atg_type_id_t type;
    atg_attr_id_t rule;
    unsigned evaluations;
    unsigned handler_calls;
    unsigned deadline_sets;
    unsigned deadlines_passed;
    bool expect_cancelled;
} fixture;

static void without_update(void* raw) {
    fixture* f = raw;
    atg_update_token_t token = {0};
    CHECK(atg_graph_clear_update(f->graph, &token) == ATG_OK);
    CHECK(!token.updating && token.evaluating == ATG_ATTR_NIL);
    CHECK(atg_graph_set_update(f->graph, token) == ATG_OK);
}

static void evaluate(atg_eval_ctx_t* eval, void* raw) {
    fixture* f = raw;
    ++f->evaluations;

    /* Invalidated by hand before the second run, which is cancelled and leaves it to the third. */
    const bool expect_modified = f->evaluations >= 2;
    bool modified = !expect_modified;
    CHECK(atg_graph_current_was_modified(f->graph, &modified) == ATG_OK && modified == expect_modified);
    CHECK(atg_graph_without_update(f->graph, without_update, f) == ATG_OK);
    atg_update_token_t token = {0};
    CHECK(atg_graph_clear_update(f->graph, &token) == ATG_OK);
    CHECK(token.updating && token.evaluating == f->rule);
    CHECK(atg_graph_set_update(f->graph, token) == ATG_OK);

    bool cancelled = !f->expect_cancelled;
    CHECK(atg_graph_cancel_update_if_needed(f->graph) == ATG_OK);
    CHECK(atg_eval_was_cancelled(eval, &cancelled) == ATG_OK && cancelled == f->expect_cancelled);
    const int32_t value = 42;
    CHECK(atg_eval_set_output(eval, &value) == ATG_OK);
}

static void run_handler(atg_callback_fn run, void* run_ctx, void* raw) {
    fixture* f = raw;
    ++f->handler_calls;
    const unsigned before = f->evaluations;
    run(run_ctx);
    CHECK(f->evaluations == before + 1);
}

static void read_twice(void* raw) {
    fixture* f = raw;
    int32_t result = 0;
    CHECK(atg_attr_get_value(f->graph, f->rule, f->type, &result) == ATG_OK && result == 42);
    CHECK(atg_attr_get_value(f->graph, f->rule, f->type, &result) == ATG_OK && result == 42);
    CHECK(f->handler_calls == 1 && f->evaluations == 1);
}

static void trace_set_deadline(void* raw, uint64_t ns) {
    fixture* f = raw;
    int64_t deadline = 0;
    CHECK(atg_graph_get_deadline(f->graph, &deadline) == ATG_OK && (uint64_t)deadline == ns);
    ++f->deadline_sets;
}

static void trace_passed_deadline(void* raw) {
    fixture* f = raw;
    ++f->deadlines_passed;
}

static void test_update_scopes(fixture* f, atg_subgraph_id_t root) {
    int64_t deadline = 1;
    bool passed = true;
    CHECK(atg_graph_get_deadline(f->graph, &deadline) == ATG_OK && deadline == 0);
    CHECK(atg_graph_has_deadline_passed(f->graph, &passed) == ATG_OK && !passed);
    CHECK(atg_graph_cancel_update_if_needed(f->graph) != ATG_OK);
    CHECK(atg_graph_without_update(f->graph, NULL, f) == ATG_ERR_INVALID_ARG);
    CHECK(atg_graph_with_main_thread_handler(f->graph, NULL, read_twice, f) == ATG_ERR_INVALID_ARG);

    const atg_rule_desc_t desc = {
        .struct_size = sizeof(desc),
        .value_type = f->type,
        .compare_mode = ATG_COMPARE_BITWISE,
        .eval = evaluate,
        .rule_ctx = f
    };
    CHECK(atg_attr_create_rule(f->graph, root, &desc, &f->rule) == ATG_OK);
    const atg_trace_table_t trace = {
        .set_deadline = trace_set_deadline,
        .passed_deadline = trace_passed_deadline
    };
    CHECK(atg_graph_set_trace_table(f->graph, &trace, f, NULL) == ATG_OK);
    const int64_t future = INT64_C(8000000000000000000);
    CHECK(atg_graph_set_deadline(f->graph, future) == ATG_OK);
    CHECK(atg_graph_get_deadline(f->graph, &deadline) == ATG_OK && deadline == future);
    CHECK(atg_graph_has_deadline_passed(f->graph, &passed) == ATG_OK && !passed);
    CHECK(atg_graph_with_main_thread_handler(f->graph, run_handler, read_twice, f) == ATG_OK);

    const int64_t past = -1000;
    f->expect_cancelled = true;
    CHECK(atg_graph_set_deadline(f->graph, past) == ATG_OK);
    CHECK(atg_graph_get_deadline(f->graph, &deadline) == ATG_OK && deadline == past);
    CHECK(atg_graph_has_deadline_passed(f->graph, &passed) == ATG_OK && passed);
    CHECK(atg_attr_invalidate_value(f->graph, f->rule) == ATG_OK);
    int32_t value = 0;
    CHECK(atg_attr_get_value(f->graph, f->rule, f->type, &value) == ATG_OK && value == 42);
    CHECK(f->evaluations == 2 && f->handler_calls == 1);
    CHECK(f->deadline_sets == 2 && f->deadlines_passed == 2);

    f->expect_cancelled = false;
    CHECK(atg_graph_set_deadline(f->graph, 0) == ATG_OK);
    CHECK(atg_graph_get_deadline(f->graph, &deadline) == ATG_OK && deadline == 0);
    CHECK(atg_graph_has_deadline_passed(f->graph, &passed) == ATG_OK && !passed);
    CHECK(atg_graph_invalidate_all_values(f->graph) == ATG_OK);
    CHECK(atg_attr_get_value(f->graph, f->rule, f->type, &value) == ATG_OK && value == 42);
    CHECK(f->evaluations == 3 && f->handler_calls == 1);

    bool modified = true;
    CHECK(atg_graph_current_was_modified(f->graph, &modified) == ATG_OK && !modified);
}

static atg_attr_id_t input(fixture* f, atg_subgraph_id_t owner) {
    atg_attr_id_t attr = ATG_ATTR_NIL;
    const int32_t value = 1;
    CHECK(atg_attr_create_input(f->graph, owner, f->type, ATG_COMPARE_BITWISE, &value, &attr) == ATG_OK);
    return attr;
}

typedef struct visits {
    atg_attr_id_t target;
    atg_attr_id_t order[8];
    size_t count;
} visits;

static bool visit(atg_attr_id_t attr, void* raw) {
    visits* seen = raw;
    CHECK(seen->count < sizeof(seen->order) / sizeof(seen->order[0]));
    seen->order[seen->count++] = attr;
    return attr == seen->target;
}

static void test_attribute_queries(fixture* f, atg_subgraph_id_t root) {
    atg_context_t* shared = NULL;
    atg_subgraph_id_t subgraph = ATG_SUBGRAPH_NIL;
    CHECK(atg_context_create_shared(f->graph, &shared) == ATG_OK);
    CHECK(atg_context_create_subgraph(shared, root, &subgraph) == ATG_OK);
    const atg_attr_id_t remote = input(f, subgraph);
    const atg_attr_id_t start = input(f, root);
    const atg_attr_id_t left = input(f, root);
    const atg_attr_id_t right = input(f, root);
    const atg_attr_id_t leaf = input(f, root);
    CHECK(atg_attr_add_input(f->graph, start, left, true) == ATG_OK);
    CHECK(atg_attr_add_input(f->graph, start, right, true) == ATG_OK);
    CHECK(atg_attr_add_input(f->graph, left, leaf, true) == ATG_OK);
    CHECK(atg_attr_add_input(f->graph, right, leaf, true) == ATG_OK);
    CHECK(atg_attr_add_input(f->graph, right, remote, true) == ATG_OK);

    uint64_t graph_id = 0, owner_graph = 0;
    atg_subgraph_id_t owner_subgraph = ATG_SUBGRAPH_NIL;
    CHECK(atg_graph_get_counter(f->graph, ATG_COUNTER_GRAPH_ID, &graph_id) == ATG_OK && graph_id != 0);
    CHECK(atg_attr_get_owner_graph(f->graph, remote, &owner_graph) == ATG_OK && owner_graph == graph_id);
    CHECK(atg_attr_get_owner_subgraph(f->graph, remote, &owner_subgraph) == ATG_OK && owner_subgraph == subgraph);
    CHECK(atg_attr_get_owner_subgraph(f->graph, leaf, &owner_subgraph) == ATG_OK && owner_subgraph == root);

    // Through its subgraph an attribute tells of which context it is.
    uint64_t own = 0, of_shared = 0, context = 0;
    CHECK(atg_graph_get_counter(f->graph, ATG_COUNTER_CONTEXT_ID, &own) == ATG_OK);
    CHECK(atg_context_get_counter(shared, ATG_COUNTER_CONTEXT_ID, &of_shared) == ATG_OK && of_shared != own);
    CHECK(atg_subgraph_get_context_id(f->graph, root, &context) == ATG_OK && context == own);
    CHECK(atg_subgraph_get_context_id(f->graph, subgraph, &context) == ATG_OK && context == of_shared);
    CHECK(atg_subgraph_get_context_id(f->graph, ATG_SUBGRAPH_NIL, &context) == ATG_ERR_INVALID_HANDLE);
    CHECK(atg_subgraph_get_context_id(NULL, root, &context) == ATG_ERR_INVALID_ARG);
    CHECK(atg_subgraph_get_context_id(f->graph, root, NULL) == ATG_ERR_INVALID_ARG);

    atg_attr_info_t before = {0}, after = {0}, other = {0};
    CHECK(atg_attr_get_info(f->graph, leaf, &before) == ATG_OK);
    CHECK(atg_attr_get_info(f->graph, right, &other) == ATG_OK);
    CHECK(before.reservation_size > 0 && before.reservation_offset != other.reservation_offset);
    CHECK(atg_attr_set_flags(f->graph, leaf, 0x02) == ATG_OK);
    const int32_t changed_value = 2;
    CHECK(atg_attr_set_value(f->graph, leaf, f->type, &changed_value, NULL) == ATG_OK);
    CHECK(atg_attr_get_info(f->graph, leaf, &after) == ATG_OK);
    CHECK(after.flags == 0x02 && after.version == before.version + 1);
    CHECK(after.reservation_offset == before.reservation_offset && after.reservation_size == before.reservation_size);

    bool found = true;
    visits seen = { .target = remote };
    CHECK(atg_graph_breadth_first_search(f->graph, start, ATG_SEARCH_INPUTS, visit, &seen, &found) == ATG_OK);
    CHECK(!found && seen.count == 4);
    CHECK(seen.order[0] == start && seen.order[3] == leaf);
    CHECK((seen.order[1] == left && seen.order[2] == right) || (seen.order[1] == right && seen.order[2] == left));

    seen.count = 0;
    CHECK(atg_graph_breadth_first_search(f->graph, start, ATG_SEARCH_INPUTS | ATG_SEARCH_GRAPH_CONTEXTS,
                                        visit, &seen, &found) == ATG_OK);
    CHECK(found && seen.order[seen.count - 1] == remote);

    seen = (visits){ .target = right };
    CHECK(atg_graph_breadth_first_search(f->graph, leaf, ATG_SEARCH_OUTPUTS, visit, &seen, &found) == ATG_OK);
    CHECK(found && seen.order[seen.count - 1] == right && seen.count <= 3);

    seen = (visits){ .target = start };
    CHECK(atg_graph_breadth_first_search(f->graph, start, 0, visit, &seen, &found) == ATG_OK);
    CHECK(found && seen.count == 1 && seen.order[0] == start);
    CHECK(atg_graph_breadth_first_search(f->graph, ATG_ATTR_NIL, 0, visit, &seen, &found) == ATG_ERR_INVALID_HANDLE);

    CHECK(atg_context_invalidate(shared) == ATG_OK);
    CHECK(atg_attr_get_owner_graph(f->graph, remote, &owner_graph) == ATG_ERR_INVALID_HANDLE);
    CHECK(atg_attr_get_owner_subgraph(f->graph, remote, &owner_subgraph) == ATG_ERR_INVALID_HANDLE);
    CHECK(atg_subgraph_get_context_id(f->graph, subgraph, &context) == ATG_ERR_INVALID_HANDLE);
    CHECK(atg_attr_get_info(f->graph, remote, &after) == ATG_ERR_INVALID_HANDLE);
    atg_context_destroy(shared);
}

int main(void) {
    fixture f = {0};
    atg_subgraph_id_t root = ATG_SUBGRAPH_NIL;
    CHECK(atg_graph_create(&f.graph) == ATG_OK);
    CHECK(atg_graph_root_subgraph(f.graph, &root) == ATG_OK);
    const atg_type_desc_t desc = {
        .struct_size = sizeof(desc),
        .size = sizeof(int32_t),
        .align = alignof(int32_t),
        .flags = ATG_TYPE_FLAG_POD,
        .name = "int32"
    };
    CHECK(atg_type_register(f.graph, &desc, &f.type) == ATG_OK);
    test_update_scopes(&f, root);
    test_attribute_queries(&f, root);
    atg_graph_destroy(f.graph);
    return EXIT_SUCCESS;
}
