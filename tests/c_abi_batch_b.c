/* C ABI checks for the batch-B surface: external with-update, description
 * options, profile event spans, and the live tracing recorder. */
#include "atomicgraph/atg_c.h"
#include <stdalign.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define CHECK(cond) \
    do { \
        if (!(cond)) { \
            fprintf(stderr, "%s:%d: CHECK FAILED: %s (last_err=%s)\n", __FILE__, __LINE__, #cond, \
                    atg_last_error_message()); \
            exit(EXIT_FAILURE); \
        } \
    } while (0)

static unsigned with_update_calls = 0;
static void count_with_update(void* user_ctx) {
    (void)user_ctx;
    ++with_update_calls;
}

int main(void) {
    atg_graph_t* g = NULL;
    CHECK(atg_graph_create(&g) == ATG_OK);
    atg_subgraph_id_t root = ATG_SUBGRAPH_NIL;
    CHECK(atg_graph_root_subgraph(g, &root) == ATG_OK);
    atg_type_id_t i32_type = 0;
    atg_type_desc_t desc = {
        .struct_size = sizeof(atg_type_desc_t),
        .size = sizeof(int32_t),
        .align = alignof(int32_t),
        .flags = ATG_TYPE_FLAG_POD,
        .name = "int32"
    };
    CHECK(atg_type_register(g, &desc, &i32_type) == ATG_OK);

    /* 1. External with-update. */
    int32_t start = 7;
    atg_attr_id_t input = ATG_ATTR_NIL;
    CHECK(atg_attr_create_input(g, root, i32_type, ATG_COMPARE_BITWISE, &start, &input) == ATG_OK);
    CHECK(atg_attr_with_update(g, input, count_with_update, NULL) == ATG_OK);
    CHECK(with_update_calls == 1);
    CHECK(atg_attr_with_update(g, ATG_ATTR_NIL, count_with_update, NULL) != ATG_OK);

    /* 2. Description with values and truncation. */
    atg_string_t text = {NULL, 0};
    CHECK(atg_graph_copy_description_ex(g, 1, 0, &text) == ATG_OK);
    CHECK(strstr(text.data, "value=7") != NULL);
    atg_string_free(text);
    CHECK(atg_graph_copy_description_ex(g, 0, 0, &text) == ATG_OK);
    CHECK(strstr(text.data, "value=") == NULL);
    atg_string_free(text);

    /* 3. Profile event spans: balanced pairs succeed, unbalanced end fails. */
    CHECK(atg_profile_begin_event(g, "phase") == ATG_OK);
    CHECK(atg_profile_end_event(g) == ATG_OK);
    CHECK(atg_profile_begin_event(g, "outer") == ATG_OK);
    CHECK(atg_profile_begin_event(g, "inner") == ATG_OK);
    CHECK(atg_profile_end_event(g) == ATG_OK);
    CHECK(atg_profile_end_event(g) == ATG_OK);
    CHECK(atg_profile_end_event(g) != ATG_OK);

    /* 4. Live tracing recorder. */
    bool active = true;
    CHECK(atg_trace_is_active(g, &active) == ATG_OK && !active);
    CHECK(atg_trace_start(g, "/tmp/atg_c_abi_batch_b.ag-trace", ATG_TRACE_MASK_ALL) == ATG_OK);
    CHECK(atg_trace_is_active(g, &active) == ATG_OK && active);
    CHECK(atg_trace_event_enabled(g, (atg_trace_mask_t)1 << ATG_TRACE_SET_VALUE, &active) == ATG_OK && active);

    int32_t next = 9;
    bool changed = false;
    CHECK(atg_attr_set_value(g, input, i32_type, &next, &changed) == ATG_OK && changed);
    CHECK(atg_trace_sync(g) == ATG_OK);
    atg_string_t path = {NULL, 0};
    CHECK(atg_trace_copy_path(g, &path) == ATG_OK);
    CHECK(strcmp(path.data, "/tmp/atg_c_abi_batch_b.ag-trace") == 0);
    atg_string_free(path);
    FILE* f = fopen("/tmp/atg_c_abi_batch_b.ag-trace", "r");
    CHECK(f != NULL);
    char header[32] = {0};
    CHECK(fgets(header, sizeof(header), f) == header);
    CHECK(strncmp(header, "AGTRACE v1", 10) == 0);
    fclose(f);

    CHECK(atg_trace_reset(g) == ATG_OK);
    CHECK(atg_trace_stop(g) == ATG_OK);
    CHECK(atg_trace_is_active(g, &active) == ATG_OK && !active);

    atg_graph_destroy(g);
    g = NULL;
    remove("/tmp/atg_c_abi_batch_b.ag-trace");
    printf("c_abi_batch_b: all checks passed\n");
    return 0;
}
