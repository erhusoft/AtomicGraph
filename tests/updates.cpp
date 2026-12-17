#include "rules/context.h"
#include "tests/check.h"
// Tests subgraph update gates, edge removal, and mixed-context traversal.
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
    {
        atg::Graph graph;
        auto root = graph.root();
        auto branch = graph.makeSubgraph(root);
        auto leaf = graph.makeSubgraph(branch);
        auto source = graph.input<int>(root, 0);
        int leafRuns = 0;
        auto value = graph.rule<int>(leaf, [&](atg::Context& c) -> atg::RuleTask {
            ++leafRuns;
            co_return co_await c.read(source);
        });
        auto reader = graph.rule<int>(root, [value](atg::Context& c) -> atg::RuleTask {
            co_return co_await c.read(value);
        });
        auto controller = graph.rule<int>(root, [&](atg::Context& c) -> atg::RuleTask {
            auto next = co_await c.read(source);
            if (next) graph.invalidate(branch);
            co_return next;
        });
        CHECK(graph.value(reader) == 0);
        CHECK(graph.value(controller) == 0);
        graph.setFlags(reader.id, 1);
        graph.setFlags(controller.id, 1);
        graph.set(source, 1);
        graph.updateSubgraph(root, 1);
        // The controller starts invalidation, but the reader still sees the leaf during this update.
        CHECK(leafRuns == 2);
        CHECK(!graph.contains(value.id));
        CHECK(graph.value(reader) == 1);
    }
    {
        atg::Graph graph;
        auto branch = graph.makeSubgraph(graph.root());
        auto source = graph.input<int>(graph.root(), 0);
        int runs = 0;
        auto leaf = graph.rule<int>(branch, [&](atg::Context& c) -> atg::RuleTask {
            ++runs;
            co_return co_await c.read(source);
        });
        auto controller = graph.rule<int>(graph.root(), [&](atg::Context& c) -> atg::RuleTask {
            auto next = co_await c.read(source);
            if (next) graph.invalidate(branch);
            co_return next;
        });
        auto reader = graph.rule<int>(graph.root(), [=](atg::Context& c) -> atg::RuleTask {
            (void)(co_await c.read(controller));
            co_return co_await c.read(leaf);
        });
        CHECK(graph.value(reader) == 0);
        graph.set(source, 1);
        // The pre-pass skips the falling `leaf`; the dynamic read inside `reader` still runs it (native 15.8.3).
        CHECK(graph.value(reader) == 1);
        CHECK(runs == 2);
    }
    {
        atg::Graph graph;
        auto parent = graph.makeSubgraph();
        auto child = graph.makeSubgraph(parent);
        auto source = graph.input<int>(child, 0);
        bool mutate = true;
        auto reader = graph.rule<int>(child, [&](atg::Context& c) -> atg::RuleTask {
            auto value = co_await c.read(source);
            if (mutate) {
                mutate = false;
                graph.withoutUpdate([&] { graph.set(source, 1); });
            }
            co_return value;
        });
        graph.setFlags(reader.id, 1);
        graph.updateSubgraph(parent, 1);
        CHECK(!graph.isDirtySubgraph(parent, 1));
        CHECK(!graph.isDirtySubgraph(child, 1));
    }
    for (bool requiresMainThread : {false, true}) {
        atg::Graph graph;
        const auto root = graph.root();
        auto source = graph.input<int>(root, 0);
        auto cleanRule = [&] {
            auto rule = graph.rule<int>(root, [](atg::Context&) -> atg::RuleTask { co_return 0; });
            CHECK(graph.value(rule) == 0);
            return rule.id;
        };
        const auto first = cleanRule(), shared = cleanRule(), sibling = cleanRule();
        const auto sharedLeaf = cleanRule(), siblingLeaf = cleanRule();
        graph.addInput(first, source.id, true);
        graph.addInput(shared, source.id, true);
        graph.addInput(shared, first, true);
        graph.addInput(sibling, first, true);
        graph.addInput(sharedLeaf, shared, true);
        graph.addInput(siblingLeaf, sibling, true);
        if (requiresMainThread) graph.requireMainThread(first, true);

        std::vector<atg::Id> order;
        const auto trace = graph.addTrace([&](const atg::TraceEvent& event) {
            if (event.kind == atg::TraceEventKind::markDirty && event.changed) order.push_back(event.primary);
        });
        graph.set(source, 1);
        graph.removeTrace(trace);
        if (requiresMainThread) {
            CHECK(order == std::vector<atg::Id>{shared, first, sibling, sharedLeaf, siblingLeaf});
        } else {
            CHECK(order == std::vector<atg::Id>{shared, first, sibling, siblingLeaf, sharedLeaf});
        }
    }
}
