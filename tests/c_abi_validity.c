/* SPDX-License-Identifier: Apache-2.0 */
/* A subgraph stops being valid when its invalidation is requested, not when it is torn down. */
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
    atg_subgraph_id_t root = 0, parent = 0, child = 0;
    int told = 0;
    atg_unique_id_t observer = 0;
    CHECK(atg_graph_create(&graph) == ATG_OK);
    CHECK(atg_graph_root_subgraph(graph, &root) == ATG_OK);
    CHECK(atg_subgraph_create(graph, root, &parent) == ATG_OK);
    CHECK(atg_subgraph_create(graph, parent, &child) == ATG_OK);
    CHECK(atg_subgraph_add_observer(graph, parent, count, &told, NULL, &observer) == ATG_OK);
    CHECK(valid(graph, parent) && valid(graph, child));

    bool was = false;
    CHECK(atg_graph_begin_deferring_invalidation(graph, &was) == ATG_OK);
    CHECK(atg_subgraph_invalidate(graph, parent) == ATG_OK);
    CHECK(!valid(graph, parent) && valid(graph, child) && told == 0);
    CHECK(atg_graph_end_deferring_invalidation(graph, was) == ATG_OK);
    CHECK(!valid(graph, parent) && !valid(graph, child) && told == 1);

    atg_graph_destroy(graph);
    return 0;
}
