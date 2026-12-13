#include "rules/context.h"
#include "tests/check.h"
// Adapted from SubgraphDirtyUpdateGateTests, SubgraphSwapRemoveTests,
// SubgraphTests and SubgraphMixedTagsTests (without native probes).
int main() {
    atg::Graph g;
    auto parent = g.makeSubgraph(), child = g.makeSubgraph(parent);
    auto foreignContext = g.makeSubgraph(parent, 2);
    auto input = g.input<int>(child, 4);
    int runs = 0;
    auto r = g.rule<int>(child, [&](atg::Context& c) -> atg::RuleTask {
        ++runs; co_return co_await c.read(input);
    });
    auto other = g.input<int>(foreignContext, 1);
    g.setFlags(other.id, 1); g.setFlags(r.id, 1);
    CHECK(g.intersects(parent, 1) && g.isDirtySubgraph(parent, 1));
    std::vector<atg::Id> visited;
    g.forEach(parent, 1, [&](atg::Id id) { visited.push_back(id); });
    CHECK(visited == std::vector<atg::Id>{r.id}); // Context boundary cuts traversal.
    g.updateSubgraph(parent, 1);
    CHECK(runs == 1 && !g.isDirtySubgraph(parent, 1));
    g.set(input, 8);
    CHECK(g.isDirtySubgraph(parent, 1));
    g.updateSubgraph(parent, 1);
    CHECK(runs == 2 && g.value(r) == 8);
    g.setFlags(r.id, 0);
    CHECK(g.intersects(parent, 1)); // Summary does not shrink.
    auto late = g.makeSubgraph(), leaf = late;
    for (int i = 0; i < 20000; ++i) leaf = g.makeSubgraph(leaf);
    auto deep = g.rule<int>(leaf, [](atg::Context&) -> atg::RuleTask { co_return 7; });
    g.setFlags(deep.id, 2);
    auto attached = g.makeSubgraph();
    g.addChild(attached, late);
    CHECK(g.isDirtySubgraph(attached, 2));
    g.updateSubgraph(attached, 2);
    CHECK(g.value(deep) == 7 && !g.isDirtySubgraph(attached, 2));
    g.invalidate(attached);
    CHECK(!g.contains(deep.id));
}
