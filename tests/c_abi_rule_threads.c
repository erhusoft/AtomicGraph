#include "atomicgraph/atg_c.h"
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

/* In which threads a rule can run, as its descriptor says it, and what its state and the main-thread handler make of it. */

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
    atg_attr_id_t input, rule;
    int32_t asked, runs;
    uint8_t during;
} fixture;

static void eval(atg_eval_ctx_t* ctx, void* raw) {
    fixture* f = raw;
    int32_t value = 0;
    ++f->runs;
    C_CHECK(atg_attr_get_value_state(f->graph, f->rule, &f->during) == ATG_OK);
    C_CHECK(atg_eval_read(ctx, f->input, f->type, &value) == ATG_OK);
    C_CHECK(atg_eval_set_output(ctx, &value) == ATG_OK);
}

static atg_rule_step_t resume(atg_eval_ctx_t* ctx, void* raw) {
    fixture* f = raw;
    int32_t value = 0;
    bool ready = false;
    C_CHECK(atg_eval_poll(ctx, f->input, f->type, &value, &ready) == ATG_OK);
    if (!ready) return (atg_rule_step_t){.kind = ATG_RULE_STEP_NEEDS_INPUT, .input = f->input};
    ++f->runs;
    C_CHECK(atg_eval_set_output(ctx, &value) == ATG_OK);
    return (atg_rule_step_t){.kind = ATG_RULE_STEP_FINISHED};
}

static void handler(atg_callback_fn run, void* run_ctx, void* raw) {
    ++((fixture*)raw)->asked;
    run(run_ctx);
}

static void read_rule(void* raw) {
    fixture* f = raw;
    int32_t value = 0;
    C_CHECK(atg_attr_get_value(f->graph, f->rule, f->type, &value) == ATG_OK && value == 1);
}

/* Makes a rule and reads it for the first time under a handler. */
static uint8_t state_after(fixture* f, atg_subgraph_id_t root, bool resumable, uint32_t threads, bool old, int32_t asked) {
    const uint32_t size = resumable ? sizeof(atg_resumable_rule_desc_t) : sizeof(atg_rule_desc_t);
    const uint32_t before = resumable ? offsetof(atg_resumable_rule_desc_t, threads) : offsetof(atg_rule_desc_t, threads);
    if (resumable) {
        const atg_resumable_rule_desc_t desc = {.struct_size = old ? before : size, .value_type = f->type,
            .compare_mode = ATG_COMPARE_BITWISE, .resume = resume, .rule_ctx = f, .threads = threads};
        C_CHECK(atg_attr_create_resumable_rule(f->graph, root, &desc, &f->rule) == ATG_OK);
    } else {
        const atg_rule_desc_t desc = {.struct_size = old ? before : size, .value_type = f->type,
            .compare_mode = ATG_COMPARE_BITWISE, .eval = eval, .rule_ctx = f, .threads = threads};
        C_CHECK(atg_attr_create_rule(f->graph, root, &desc, &f->rule) == ATG_OK);
    }
    f->asked = f->runs = 0;
    C_CHECK(atg_graph_with_main_thread_handler(f->graph, handler, read_rule, f) == ATG_OK);
    C_CHECK(f->asked == asked && f->runs == 1);
    uint8_t state = 0;
    C_CHECK(atg_attr_get_value_state(f->graph, f->rule, &state) == ATG_OK);
    return state;
}

int main(void) {
    uint32_t major = 0, minor = 0;
    atg_abi_version(&major, &minor);
    C_CHECK(major == 1 && minor >= 10);
    fixture f = {0};
    atg_subgraph_id_t root = ATG_SUBGRAPH_NIL;
    C_CHECK(atg_graph_create(&f.graph) == ATG_OK && atg_graph_root_subgraph(f.graph, &root) == ATG_OK);
    const atg_type_desc_t type = {.struct_size = sizeof type, .size = 4, .align = 4, .flags = ATG_TYPE_FLAG_POD, .name = "int"};
    C_CHECK(atg_type_register(f.graph, &type, &f.type) == ATG_OK);
    const int32_t one = 1;
    C_CHECK(atg_attr_create_input(f.graph, root, f.type, ATG_COMPARE_BITWISE, &one, &f.input) == ATG_OK);

    const uint8_t main_bits = ATG_VALUE_STATE_VALUE_EXISTS | ATG_VALUE_STATE_MAIN_THREAD | ATG_VALUE_STATE_REQUIRES_MAIN_THREAD;
    for (int resumable = 0; resumable < 2; ++resumable) {
        C_CHECK(state_after(&f, root, resumable, ATG_RULE_MAIN_THREAD, false, 1) == main_bits);
        C_CHECK(state_after(&f, root, resumable, ATG_RULE_ASYNC, false, 1) == main_bits);
        C_CHECK(state_after(&f, root, resumable, ATG_RULE_ANY_THREAD, false, 0) == ATG_VALUE_STATE_VALUE_EXISTS);
        C_CHECK(state_after(&f, root, resumable, ATG_RULE_ANY_THREAD | ATG_RULE_ASYNC, false, 0) == ATG_VALUE_STATE_VALUE_EXISTS);
        /* A descriptor from before there were threads needs the main one, whatever comes after it. */
        C_CHECK(state_after(&f, root, resumable, ATG_RULE_ANY_THREAD, true, 1) == main_bits);
    }
    C_CHECK(state_after(&f, root, false, ATG_RULE_ANY_THREAD, false, 0) == ATG_VALUE_STATE_VALUE_EXISTS);
    C_CHECK(f.during == (ATG_VALUE_STATE_DIRTY | ATG_VALUE_STATE_PENDING | ATG_VALUE_STATE_UPDATING));

    uint8_t state = 0;
    C_CHECK(atg_attr_invalidate_value(f.graph, f.input) == ATG_OK);
    C_CHECK(atg_attr_get_value_state(f.graph, f.input, &state) == ATG_OK && state == ATG_VALUE_STATE_VALUE_EXISTS);
    C_CHECK(atg_attr_invalidate_value(f.graph, f.rule) == ATG_OK);
    C_CHECK(atg_attr_get_value_state(f.graph, f.rule, &state) == ATG_OK);
    C_CHECK(state == (ATG_VALUE_STATE_DIRTY | ATG_VALUE_STATE_PENDING | ATG_VALUE_STATE_VALUE_EXISTS | ATG_VALUE_STATE_SELF_MODIFIED));
    atg_graph_destroy(f.graph);
    return 0;
}
