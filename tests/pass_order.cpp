// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  pass_order.cpp
//
// The order in which a pass runs the rules of a subgraph, and what it does with those that change meanwhile.
#include "atomicgraph/atg_c.h"
#include "rules/context.h"
#include "tests/check.h"
#include <cstddef>
#include <functional>
#include <map>
#include <string>
#include <vector>

using namespace atg;

namespace {
/// Some rules of a subgraph that say when they run, and may do something else then.
struct Row {
    Graph& g;
    Id owner;
    std::vector<Attribute<int>> rules;
    std::map<int, std::function<void()>> then;
    std::string log;

    Row(Graph& g, Id owner, int count) : g(g), owner(owner) { while (count--) add(); }
    int add() {
        const auto i = static_cast<int>(rules.size());
        rules.push_back(g.rule<int>(owner, [this, i](Context&) -> RuleTask {
            log += std::to_string(i);
            if (auto body = then.extract(i)) body.mapped()();
            co_return i;
        }));
        return i;
    }
    void flag(std::initializer_list<int> order, std::uint8_t flags = 1) { for (auto i : order) g.setFlags(rules[static_cast<std::size_t>(i)].id, flags); }
    void invalidate(int i) { g.invalidateValue(rules[static_cast<std::size_t>(i)].id); }
    std::string pass(std::uint8_t flags = 1) { g.updateSubgraph(owner, flags); return std::exchange(log, {}); }
    std::string again(std::uint8_t flags = 1) {
        for (std::size_t i = 0; i < rules.size(); ++i) invalidate(static_cast<int>(i));
        return pass(flags);
    }
};

void theLastFlaggedGoesFirst() {
    Graph g;
    Row r(g, g.root(), 5);
    r.flag({2, 0, 3, 1});
    CHECK(r.pass() == "1302" && r.again() == "1302");
    // Other flags leave it where it is. Without any it loses its place.
    r.flag({2}, 3); CHECK(r.again() == "1302");
    r.flag({2}, 0); CHECK(r.again() == "130");
    r.flag({2, 4}); CHECK(r.again() == "42130");
    std::string visited;
    g.forEach(g.root(), 1, [&](Id id) { for (std::size_t i = 0; i < 5; ++i) if (r.rules[i].id == id) visited += std::to_string(i); });
    CHECK(visited == "42130");
}

void thoseThatChangeMeanwhile() {
    Graph g;
    Row r(g, g.root(), 6);
    r.flag({4, 0, 1, 3});
    // One that loses its flags has its turn all the same, and one that gets them or is new goes after the rest.
    r.then[3] = [&] { r.flag({0}, 0); };
    CHECK(r.pass() == "3104" && r.again() == "314");
    r.flag({0});
    r.then[0] = [&] { r.flag({5}); };
    CHECK(r.again() == "03145" && r.again() == "50314");
    r.then[5] = [&] { const auto made = r.add(); r.flag({made}); };
    CHECK(r.again() == "503146" && r.again() == "650314");
    // One that was up to date when the pass began goes after those that were not, wherever it is.
    r.invalidate(6); r.invalidate(4);
    r.then[6] = [&] { r.invalidate(3); };
    CHECK(r.pass() == "643");
}

void whatTheParentsHear() {
    Graph g;
    const auto over = g.makeStandaloneSubgraph(), first = g.makeStandaloneSubgraph(), second = g.makeStandaloneSubgraph();
    g.addChild(over, first); g.addChild(over, second);
    Row waits(g, first, 2), runs(g, second, 1);
    waits.flag({0}, 1); waits.flag({1}, 4); runs.flag({0});
    g.updateSubgraph(over, 255);
    // The same flags as it has are nothing new, also for one that is running and so not up to date yet.
    runs.then[0] = [&] { runs.flag({0}); };
    runs.invalidate(0); g.updateSubgraph(over, 1);
    CHECK(!g.isDirtySubgraph(over, 255) && !g.isDirtySubgraph(second, 255));
    runs.then[0] = [&] { runs.flag({0}, 2); runs.flag({0}); };
    runs.invalidate(0); g.updateSubgraph(over, 1);
    CHECK(g.isDirtySubgraph(over, 1) && !g.isDirtySubgraph(second, 1) && g.isDirtySubgraph(second, 2));
    g.updateSubgraph(over, 255);
    // When there is more to do in one that waits for its turn, those over it hear again of all of it.
    runs.then[0] = [&] { waits.invalidate(1); };
    runs.invalidate(0); waits.invalidate(0); g.updateSubgraph(over, 1);
    CHECK(g.isDirtySubgraph(over, 1) && g.isDirtySubgraph(over, 4));
    CHECK(!g.isDirtySubgraph(first, 1) && g.isDirtySubgraph(first, 4));
}

/// How many rules fit in the first page, by the order of a visit once they have their flags from the last to the first.
int inAPage(uint32_t structSize, uint32_t size, uint32_t alignment) {
    atg_graph_t* g = nullptr;
    CHECK(atg_graph_create(&g) == ATG_OK);
    atg_subgraph_id_t root = 0;
    CHECK(atg_graph_root_subgraph(g, &root) == ATG_OK);
    atg_type_desc_t number{};
    number.struct_size = sizeof(number); number.size = sizeof(int); number.align = alignof(int); number.flags = ATG_TYPE_FLAG_POD;
    atg_type_id_t type = 0;
    CHECK(atg_type_register(g, &number, &type) == ATG_OK);
    std::vector<atg_attr_id_t> all(40), visited;
    for (auto& one : all) {
        atg_rule_desc_t rule{};
        rule.struct_size = structSize; rule.value_type = type; rule.compare_mode = ATG_COMPARE_BITWISE;
        rule.eval = [](atg_eval_ctx_t*, void*) {};
        rule.body_size = size; rule.body_alignment = alignment;
        CHECK(atg_attr_create_rule(g, root, &rule, &one) == ATG_OK);
    }
    for (auto one = all.rbegin(); one != all.rend(); ++one) CHECK(atg_attr_set_flags(g, *one, 1) == ATG_OK);
    CHECK(atg_subgraph_for_each(g, root, 1, [](atg_attr_id_t id, void* to) { static_cast<std::vector<atg_attr_id_t>*>(to)->push_back(id); }, &visited) == ATG_OK);
    CHECK(visited.size() == all.size());
    int count = 0;
    while (visited.at(visited.size() - 1 - static_cast<std::size_t>(count)) != all[0]) ++count;
    atg_graph_destroy(g);
    return count + 1;
}

void theSizeOfARule() {
    const uint32_t now = sizeof(atg_rule_desc_t), before = offsetof(atg_rule_desc_t, body_alignment);
    const auto asAClosure = inAPage(now, 16, 8);
    CHECK(inAPage(now, 0, 0) == asAClosure && inAPage(before, 120, 8) == asAClosure);
    CHECK(inAPage(now, 0, 1) > asAClosure && inAPage(now, 120, 8) < asAClosure);
    // One that is too big for a page is somewhere else.
    CHECK(inAPage(now, 600, 8) == inAPage(now, 8, 8));
}
}

int main() {
    theLastFlaggedGoesFirst();
    thoseThatChangeMeanwhile();
    whatTheParentsHear();
    theSizeOfARule();
}
