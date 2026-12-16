#include "atomicgraph/atg_c.h"
#include <stdalign.h>
#include <stdbool.h>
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

/* A type whose own equality ignores `tag`. Native compares such a type by its bytes until its layout is ready. */
typedef struct tagged_t { int32_t value; int32_t tag; } tagged_t;

static bool tagged_equal(const void* lhs, const void* rhs, void* ctx) {
    (void)ctx;
    return ((const tagged_t*)lhs)->value == ((const tagged_t*)rhs)->value;
}

int main(void) {
    atg_graph_t* g = NULL;
    C_CHECK(atg_graph_create(&g) == ATG_OK);
    atg_subgraph_id_t root = ATG_SUBGRAPH_NIL;
    C_CHECK(atg_graph_root_subgraph(g, &root) == ATG_OK);

    atg_type_desc_t desc = {
        .struct_size = sizeof(atg_type_desc_t),
        .size = sizeof(tagged_t), .align = alignof(tagged_t),
        .flags = ATG_TYPE_FLAG_POD | ATG_TYPE_FLAG_LAYOUT_PENDING, .name = "tagged",
        .equal = tagged_equal
    };
    atg_type_id_t type = ATG_TYPE_NIL;
    C_CHECK(atg_type_register(g, &desc, &type) == ATG_OK);

    tagged_t a = {10, 1}, b = {10, 2}; /* equal by ==, different bytes */
    atg_attr_id_t in = ATG_ATTR_NIL;
    C_CHECK(atg_attr_create_input(g, root, type, ATG_COMPARE_EQUATABLE_ALWAYS, &a, &in) == ATG_OK);

    /* Cold: the layout is not ready, so the write is compared by bytes and counts as a change. */
    bool changed = false;
    C_CHECK(atg_attr_set_value(g, in, type, &b, &changed) == ATG_OK);
    C_CHECK(changed == true);

    /* Ready: the type's own equality applies and the same kind of write is cut. */
    C_CHECK(atg_type_set_ready(g, type) == ATG_OK);
    tagged_t c = {10, 3};
    changed = true;
    C_CHECK(atg_attr_set_value(g, in, type, &c, &changed) == ATG_OK);
    C_CHECK(changed == false);

    /* Errors. */
    C_CHECK(atg_type_set_ready(g, ATG_TYPE_NIL) != ATG_OK);
    C_CHECK(atg_type_set_ready(NULL, type) != ATG_OK);

    atg_graph_destroy(g);
    puts("c_abi_cold_layout ok");
    return 0;
}
