#include "rules/context.h"
#include "tests/check.h"
#include <vector>
// Tests dependency registration, read options, and version propagation.
int main() {
    atg::Graph g;
    auto root = g.root();
    auto a = g.input<int>(root, 1), b = g.input<int>(root, 2);
    std::vector<bool> changes;
    auto r = g.stateful<int>(root, [&](atg::Context& c) -> atg::RuleTask {
        co_await c.read(a); co_await c.read(b);
        changes.push_back(c.hasChanged(a.id));
        changes.push_back(c.anyInputsChanged({a.id}));
        co_return c.previous<int>().value_or(0) + 1;
    });
    CHECK(g.value(r) == 1);
    CHECK(changes == std::vector<bool>({true, true}));
    changes.clear(); g.set(b, 4);
    CHECK(g.value(r) == 2);
    CHECK(changes == std::vector<bool>({false, true}));
    auto isolated = g.rule<int>(root, [=](atg::Context& c) -> atg::RuleTask {
        co_return co_await c.read(a, false);
    });
    CHECK(g.value(isolated) == 1 && g.inputs(isolated.id).empty());
    g.set(a, 3);
    CHECK(g.value(isolated) == 1);
    int manualRuns = 0;
    auto manualSource = g.rule<int>(root, [&](atg::Context&) -> atg::RuleTask {
        ++manualRuns; co_return 99;
    });
    auto manual = g.input<int>(root, 42);
    g.addInput(manual.id, manualSource.id, true);
    g.invalidateValue(manualSource.id);
    CHECK(g.value(manual) == 42 && manualRuns == 0);
    auto manualReader = g.rule<int>(root, [=](atg::Context& c) -> atg::RuleTask {
        co_return co_await c.read(manual);
    });
    CHECK(g.value(manualReader) == 42 && manualRuns == 1);
    int oldRuns = 0, newRuns = 0;
    auto oldSource = g.rule<int>(root, [&](atg::Context&) -> atg::RuleTask {
        ++oldRuns; co_return 10;
    });
    auto newSource = g.rule<int>(root, [&](atg::Context&) -> atg::RuleTask {
        ++newRuns; co_return 20;
    });
    auto ind = g.indirect(root, oldSource);
    auto producer = g.rule<int>(root, [&](atg::Context&) -> atg::RuleTask {
        g.setSource(ind.id, newSource.id); co_return 0;
    });
    g.setDependency(ind.id, producer.id);
    CHECK(g.value(ind) == 20 && oldRuns == 0 && newRuns == 1);
    auto other = g.input<int>(root, 20);
    int runs = 0;
    auto reader = g.rule<int>(root, [&](atg::Context& c) -> atg::RuleTask {
        ++runs; co_return co_await c.read(ind);
    });
    CHECK(g.value(reader) == 20 && runs == 1);
    g.setSource(ind.id, other.id);
    CHECK(g.value(reader) == 20 && runs == 2);
    g.setSource(ind.id, other.id);
    CHECK(!g.isDirty(reader.id));
    g.resetSource(ind.id);
    CHECK(g.value(reader) == 10);
    {
        atg::Graph graph;
        auto a = graph.input<int>(graph.root(), 0);
        auto b = graph.input<int>(graph.root(), 0);
        int runs = 0;
        auto reader = graph.rule<int>(graph.root(), [&](atg::Context& c) -> atg::RuleTask {
            if (++runs == 1) {
                (void)(co_await c.read(a));
                (void)(co_await c.read(b));
                co_return 7;
            }
            CHECK(c.anyInputsChanged({a.id}));
            co_return atg::keepValue;
        });
        CHECK(graph.value(reader) == 7);
        graph.set(a, 1);
        graph.set(b, 1);
        CHECK(graph.value(reader) == 7);
        CHECK(graph.inputs(reader.id).size() == 2);
        graph.set(b, 2);
        CHECK(graph.value(reader) == 7);
        CHECK(runs == 3);
    }
    {
        atg::Graph graph;
        auto a = graph.input<int>(graph.root(), 0);
        auto b = graph.input<int>(graph.root(), 0);
        int runs = 0;
        auto reader = graph.rule<int>(graph.root(), [&](atg::Context& c) -> atg::RuleTask {
            if (++runs == 1) {
                (void)(co_await c.read(a));
                (void)(co_await c.read(b));
                co_return 3;
            }
            CHECK(c.anyInputsChanged());
            co_return atg::keepValue;
        });
        CHECK(graph.value(reader) == 3);
        graph.set(a, 1);
        CHECK(graph.value(reader) == 3);
        CHECK(graph.inputs(reader.id) == std::vector<atg::Id>{a.id});
        graph.set(b, 1);
        CHECK(graph.value(reader) == 3);
        CHECK(runs == 2);
    }
    {
        atg::Graph graph;
        auto cold = graph.rule<int>(graph.root(), [](atg::Context&) -> atg::RuleTask { co_return 1; });
        auto reader = graph.rule<int>(graph.root(), [&](atg::Context& c) -> atg::RuleTask {
            graph.recordDynamicRead(c.attribute(), cold.id);
            co_return 7;
        });
        CHECK(graph.value(reader) == 7);
        CHECK(!graph.hasValue(cold.id));
        CHECK(graph.isDirty(cold.id));
        CHECK(!graph.isDirty(reader.id));
        CHECK(graph.value(cold) == 1);
        graph.invalidateValue(cold.id);
        auto pendingReader = graph.rule<int>(graph.root(), [&](atg::Context& c) -> atg::RuleTask {
            graph.recordDynamicRead(c.attribute(), cold.id);
            co_return 7;
        });
        CHECK(graph.value(pendingReader) == 7);
        CHECK(graph.isDirty(cold.id));
        CHECK(!graph.isDirty(pendingReader.id));
    }
    {
        atg::Graph graph;
        auto root = graph.root();
        auto gate = graph.input<bool>(root, true);
        auto first = graph.input<int>(root, 1);
        auto second = graph.input<int>(root, 2);
        auto reader = graph.rule<int>(root, [&](atg::Context& c) -> atg::RuleTask {
            if (!(co_await c.read(gate))) co_return 0;
            auto a = co_await c.read(first);
            co_return a + (co_await c.read(second));
        });
        CHECK(graph.value(reader) == 3);
        std::vector<atg::Id> removed;
        graph.addTrace([&](const atg::TraceEvent& event) {
            if (event.kind == atg::TraceEventKind::removeEdge && event.primary == reader.id)
                removed.push_back(event.secondary);
        });
        graph.set(gate, false);
        CHECK(graph.value(reader) == 0);
        CHECK((removed == std::vector<atg::Id>{second.id, first.id}));
    }
    {
        atg::Graph graph;
        auto root = graph.root();
        auto source = graph.input<int>(root, 0);
        auto reader = [&](atg::Attribute<int> input) {
            return graph.rule<int>(root, [input](atg::Context& c) -> atg::RuleTask {
                co_return co_await c.read(input);
            });
        };
        auto a = reader(source);
        auto childA = reader(a);
        auto b = reader(source);
        auto childB = reader(b);
        CHECK(graph.value(childA) == 0);
        CHECK(graph.value(childB) == 0);
        std::vector<atg::Id> dirtied;
        graph.addTrace([&](const atg::TraceEvent& event) {
            if (event.kind == atg::TraceEventKind::markDirty && event.changed) dirtied.push_back(event.primary);
        });
        graph.set(source, 1);
        CHECK((dirtied == std::vector<atg::Id>{b.id, a.id, childA.id, childB.id}));
    }
    // A reader that does not prefetch an input runs again whenever that input was invalidated, even if its value ends up
    // the same; one that prefetches it does not. Wide readers keep each edge apart from the others.
    for (const bool prefetches : {false, true}) {
        atg::Graph graph;
        auto root = graph.root();
        auto source = graph.input<int>(root, 1);
        std::vector<atg::Attribute<int>> others;
        for (int i = 0; i < 40; ++i) others.push_back(graph.input<int>(root, i));
        auto sign = graph.rule<int>(root, [&](atg::Context& c) -> atg::RuleTask {
            co_return (co_await c.read(source)) > 0 ? 1 : -1;
        });
        CHECK(graph.value(sign) == 1);
        int runs = 0;
        auto reader = graph.rule<int>(root, [&](atg::Context& c) -> atg::RuleTask {
            ++runs;
            graph.recordDynamicRead(c.attribute(), sign.id, prefetches);
            for (auto other : others) (void)co_await c.read(other);
            co_return runs;
        });
        CHECK(graph.value(reader) == 1);
        for (int i = 2; i < 5; ++i) {
            graph.set(source, i);
            CHECK(graph.value(sign) == 1);
            CHECK(graph.value(reader) == (prefetches ? 1 : i));
        }
        graph.verify();
    }

}
