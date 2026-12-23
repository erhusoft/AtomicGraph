// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  attribute_table.cpp

#include "c_abi/atg_c_internal.h"
#include "tests/check.h"

namespace {
bool sameInt(const void* a, const void* b, void*) { return *static_cast<const int*>(a) == *static_cast<const int*>(b); }
void answer(atg_eval_ctx_t* ctx, void*) {
    const int value = 42;
    CHECK(atg_eval_set_output(ctx, &value) == ATG_OK);
}
}

// What the C ABI remembers of an attribute goes with the node: a screen that comes and goes takes no more room each time.
int main() {
    atg_graph_t* graph = nullptr;
    CHECK(atg_graph_create(&graph) == ATG_OK);
    atg_type_desc_t desc{};
    desc.struct_size = sizeof(desc);
    desc.size = sizeof(int);
    desc.align = alignof(int);
    desc.flags = ATG_TYPE_FLAG_POD;
    desc.equal = sameInt;
    desc.name = "int";
    atg_type_id_t type = ATG_TYPE_NIL, other = ATG_TYPE_NIL;
    CHECK(atg_type_register(graph, &desc, &type) == ATG_OK);
    desc.name = "other";
    CHECK(atg_type_register(graph, &desc, &other) == ATG_OK);
    atg_subgraph_id_t root = ATG_SUBGRAPH_NIL;
    CHECK(atg_graph_root_subgraph(graph, &root) == ATG_OK);

    atg_rule_desc_t rule{};
    rule.struct_size = sizeof(rule);
    rule.value_type = type;
    rule.eval = answer;

    std::size_t peak = 0;
    atg_attr_id_t dead = ATG_ATTR_NIL;
    for (int turn = 0; turn < 200; ++turn) {
        atg_subgraph_id_t screen = ATG_SUBGRAPH_NIL;
        CHECK(atg_subgraph_create(graph, root, &screen) == ATG_OK);
        atg_attr_id_t last = ATG_ATTR_NIL;
        for (int i = 0; i < 50; ++i) {
            atg_attr_id_t input = ATG_ATTR_NIL;
            CHECK(atg_attr_create_input(graph, screen, type, ATG_COMPARE_EQUATABLE_ALWAYS, &i, &input) == ATG_OK);
            CHECK(atg_attr_create_rule(graph, screen, &rule, &last) == ATG_OK);
        }
        int value = 0;
        CHECK(atg_attr_get_value(graph, last, type, &value) == ATG_OK && value == 42);
        CHECK(atg_attr_get_value(graph, last, other, &value) == ATG_ERR_TYPE_MISMATCH);
        if (dead) {
            // Its slot belongs to another attribute by now.
            CHECK(atg_attr_get_value(graph, dead, type, &value) == ATG_ERR_INVALID_HANDLE);
            CHECK(atg_attr_set_value(graph, dead, type, &value, nullptr) == ATG_ERR_INVALID_HANDLE);
        }
        CHECK(atg_subgraph_invalidate(graph, screen) == ATG_OK);
        CHECK(atg_attr_get_value(graph, last, type, &value) == ATG_ERR_INVALID_HANDLE);
        dead = last;
        if (turn == 0) peak = graph->attributes.size();
        CHECK(graph->attributes.size() == peak);
    }

    // An offset cannot be written, but the attribute that takes its slot later can.
    atg_attr_id_t source = ATG_ATTR_NIL, part = ATG_ATTR_NIL;
    int value = 7;
    CHECK(atg_attr_create_input(graph, root, type, ATG_COMPARE_EQUATABLE_ALWAYS, &value, &source) == ATG_OK);
    atg_subgraph_id_t screen = ATG_SUBGRAPH_NIL;
    CHECK(atg_subgraph_create(graph, root, &screen) == ATG_OK);
    CHECK(atg_attr_create_offset(graph, screen, source, type, 0, ATG_COMPARE_EQUATABLE_ALWAYS, &part) == ATG_OK);
    CHECK(atg_attr_set_value(graph, part, type, &value, nullptr) == ATG_ERR_INVALID_HANDLE);
    CHECK(atg_subgraph_invalidate(graph, screen) == ATG_OK);
    atg_attr_id_t next = ATG_ATTR_NIL;
    CHECK(atg_attr_create_input(graph, root, type, ATG_COMPARE_EQUATABLE_ALWAYS, &value, &next) == ATG_OK);
    CHECK(atg::Id::fromRaw(next).index() == atg::Id::fromRaw(part).index());
    CHECK(atg_attr_set_value(graph, next, type, &value, nullptr) == ATG_OK);
    atg_graph_destroy(graph);
}
