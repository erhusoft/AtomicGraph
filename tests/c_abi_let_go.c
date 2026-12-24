/* SPDX-License-Identifier: Apache-2.0 */
/* A subgraph that somebody holds ends when nobody does any more, and those who observe a graph are told of its end. */
#include "atomicgraph/atg_c.h"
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

static void count(void* raw) { ++*(int*)raw; }

static bool valid(atg_graph_t* graph, atg_subgraph_id_t subgraph) {
    bool out = false;
    CHECK(atg_subgraph_is_valid(graph, subgraph, &out) == ATG_OK);
    return out;
}

int main(void) {
    atg_graph_t* graph = NULL;
    atg_subgraph_id_t root = 0, held = 0, other = 0, owner = 0;
    atg_subgraph_ref_t *first = NULL, *second = NULL, *left = NULL;
    atg_unique_id_t observer = 0;
    atg_type_id_t type = 0;
    atg_attr_id_t input = 0;
    int told = 0, others = 0, one = 1;
    bool was = false;
    CHECK(atg_graph_create(&graph) == ATG_OK);
    CHECK(atg_graph_root_subgraph(graph, &root) == ATG_OK);
    CHECK(atg_subgraph_create(graph, root, &held) == ATG_OK && atg_subgraph_create(graph, root, &other) == ATG_OK);
    CHECK(atg_subgraph_add_observer(graph, held, count, &told, NULL, &observer) == ATG_OK);
    CHECK(atg_subgraph_add_observer(graph, other, count, &others, NULL, &observer) == ATG_OK);
    const atg_type_desc_t desc = {
        .struct_size = sizeof(atg_type_desc_t), .size = sizeof(int), .align = sizeof(int), .flags = ATG_TYPE_FLAG_POD, .name = "int"};
    CHECK(atg_type_register(graph, &desc, &type) == ATG_OK);
    CHECK(atg_attr_create_input(graph, held, type, ATG_COMPARE_BITWISE, &one, &input) == ATG_OK);

    CHECK(atg_subgraph_retain(graph, held, &first) == ATG_OK && first);
    CHECK(atg_subgraph_retain(graph, held, &second) == ATG_OK && second);
    CHECK(atg_subgraph_retain(graph, other, &left) == ATG_OK);
    CHECK(atg_subgraph_release(first) == ATG_OK && valid(graph, held) && told == 0);

    CHECK(atg_graph_begin_deferring_invalidation(graph, &was) == ATG_OK);
    CHECK(atg_attr_get_owner_subgraph(graph, input, &owner) == ATG_OK && owner == held);
    CHECK(atg_subgraph_release(second) == ATG_OK && !valid(graph, held) && told == 0);
    /* Nobody can have it again, though its attributes are still there. */
    CHECK(atg_attr_get_owner_subgraph(graph, input, &owner) == ATG_OK && owner == ATG_SUBGRAPH_NIL);
    CHECK(atg_subgraph_retain(graph, held, &first) == ATG_ERR_INVALID_HANDLE && !first);
    CHECK(atg_graph_end_deferring_invalidation(graph, was) == ATG_OK && told == 1);
    CHECK(atg_subgraph_retain(graph, held, &first) == ATG_ERR_INVALID_HANDLE && !first);

    CHECK(atg_subgraph_retain(graph, ATG_SUBGRAPH_NIL, &first) == ATG_ERR_INVALID_HANDLE);
    CHECK(atg_subgraph_retain(NULL, other, &first) == ATG_ERR_INVALID_ARG);
    CHECK(atg_subgraph_retain(graph, other, NULL) == ATG_ERR_INVALID_ARG);
    CHECK(atg_subgraph_release(NULL) == ATG_ERR_INVALID_ARG);

    CHECK(others == 0);
    atg_graph_destroy(graph);
    CHECK(others == 1);
    /* It can be let go after the graph. */
    CHECK(atg_subgraph_release(left) == ATG_OK && others == 1);

    /* Of one that has been invalidated already nobody is told again. */
    CHECK(atg_graph_create(&graph) == ATG_OK && atg_graph_root_subgraph(graph, &root) == ATG_OK);
    CHECK(atg_subgraph_create(graph, root, &other) == ATG_OK);
    CHECK(atg_subgraph_add_observer(graph, other, count, &others, NULL, &observer) == ATG_OK);
    CHECK(atg_graph_invalidate(graph) == ATG_OK && others == 2);
    atg_graph_destroy(graph);
    CHECK(others == 2);
    atg_graph_destroy(NULL);
    return 0;
}
