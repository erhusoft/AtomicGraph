#include "rules/context.h"
#include "tests/check.h"
#include <string>
// Tests rule evaluation, stateful values, and deep cold chains.
int main() {
    atg::Graph g;
    auto root = g.root();
    auto a = g.input<int>(root, 2);
    int parityRuns = 0, labelRuns = 0;
    auto parity = g.rule<int>(root, [&](atg::Context& c) -> atg::RuleTask {
        ++parityRuns; co_return (co_await c.read(a)) % 2;
    });
    auto label = g.rule<std::string>(root, [&](atg::Context& c) -> atg::RuleTask {
        ++labelRuns; co_return std::string((co_await c.read(parity)) ? "odd" : "even");
    });
    CHECK(parityRuns == 0);
    CHECK(g.value(label) == "even");
    CHECK(parityRuns == 1 && labelRuns == 1);
    g.set(a, 4);
    CHECK(g.value(label) == "even");
    CHECK(parityRuns == 2 && labelRuns == 1);
    g.set(a, 5);
    CHECK(g.value(label) == "odd");
    CHECK(parityRuns == 3 && labelRuns == 2);
    auto selector = g.input<bool>(root, false);
    auto b = g.input<int>(root, 22);
    auto branch = g.rule<int>(root, [=](atg::Context& c) -> atg::RuleTask {
        co_return (co_await c.read(selector)) ? co_await c.read(b) : co_await c.read(a);
    });
    CHECK(g.value(branch) == 5);
    g.set(selector, true);
    CHECK(g.value(branch) == 22);
    CHECK(g.inputs(branch.id) == std::vector<atg::Id>({selector.id, b.id}));
    g.set(a, 9);
    CHECK(!g.isDirty(branch.id));
    // A stateful rule created with an initial value is up to date with that value: the
    // body runs only after invalidation, as in native AttributeGraph (macOS 15.8.3).
    auto sum = g.stateful<int>(root, [=](atg::Context& c) -> atg::RuleTask {
        auto next = co_await c.read(a);
        co_return c.previous<int>().value_or(0) + next;
    }, 0);
    CHECK(g.value(sum) == 0);
    g.set(a, 3);
    CHECK(g.value(sum) == 0); // The body never ran, so no dependency on `a` was recorded.
    g.invalidateValue(sum.id);
    CHECK(g.value(sum) == 3); // previous(0) + a(3): the body runs after invalidation.
    g.set(a, 4);
    CHECK(g.value(sum) == 7);
    auto keep = g.stateful<int>(root, [=](atg::Context& c) -> atg::RuleTask {
        co_await c.read(a); co_return atg::keepValue;
    }, 7);
    CHECK(g.value(keep) == 7); // The initial value is returned without running the body.
    g.invalidateValue(keep.id);
    auto version = g.version(keep.id);
    CHECK(g.value(keep) == 7 && g.version(keep.id) == version); // keepValue keeps the committed value.
    auto missing = g.stateful<int>(root, [](atg::Context&) -> atg::RuleTask {
        co_return atg::keepValue;
    });
    rejects([&] { g.value(missing); });
    CHECK(g.value(label) == "even"); // Recovery after failed evaluation.
    atg::Attribute<int> cycle;
    cycle = g.rule<int>(root, [&](atg::Context& c) -> atg::RuleTask {
        co_return co_await c.read(cycle);
    });
    rejects([&] { g.value(cycle); });
    auto chain = a;
    for (int i = 0; i < 30000; ++i) {
        chain = g.rule<int>(root, [source = chain](atg::Context& c) -> atg::RuleTask {
            co_return (co_await c.read(source)) + 1;
        });
    }
    CHECK(g.value(chain) == 30004);
    g.set(a, 10);
    CHECK(g.value(chain) == 30010);
    CHECK(g.maxUpdateDepth() >= 30000);
    {
        atg::Graph graph;
        bool modified = false;
        auto reader = graph.rule<int>(graph.root(), [&](atg::Context&) -> atg::RuleTask {
            modified = graph.currentWasModified();
            co_return 9;
        });
        CHECK(graph.value(reader) == 9);
        CHECK(!modified);
        graph.invalidateValue(reader.id);
        CHECK(graph.value(reader) == 9);
        CHECK(modified);
        modified = false;
        graph.invalidateAllValues();
        CHECK(graph.value(reader) == 9);
        CHECK(!modified);
    }
    {
        atg::Graph graph;
        auto source = graph.input<int>(graph.root(), 0);
        auto intermediate = graph.rule<int>(graph.root(), [source](atg::Context& c) -> atg::RuleTask {
            co_return co_await c.read(source);
        });
        bool mutate = true;
        auto reader = graph.rule<int>(graph.root(), [&](atg::Context& c) -> atg::RuleTask {
            auto value = co_await c.read(intermediate);
            if (mutate) {
                mutate = false;
                graph.withoutUpdate([&] { graph.set(source, 1); });
            }
            co_return value;
        });
        CHECK(graph.value(reader) == 0);
        CHECK(graph.isDirty(intermediate.id));
        CHECK(!atg::hasFlag(graph.valueState(intermediate.id), atg::ValueState::pending));
        CHECK(graph.isDirty(reader.id));
        CHECK(graph.value(reader) == 1);
        CHECK(!graph.isDirty(reader.id));
    }

    {
        atg::Graph graph;
        auto source = graph.input<int>(graph.root(), 0);
        auto intermediate = graph.rule<int>(graph.root(), [source](atg::Context& c) -> atg::RuleTask {
            co_return (co_await c.read(source)) % 2;
        });
        bool mutate = false;
        int runs = 0;
        auto reader = graph.rule<int>(graph.root(), [&](atg::Context& c) -> atg::RuleTask {
            ++runs;
            auto value = co_await c.read(intermediate);
            if (mutate) {
                mutate = false;
                graph.withoutUpdate([&] { graph.set(source, 2); });
            }
            co_return value;
        });
        CHECK(graph.value(reader) == 0);
        mutate = true;
        graph.invalidateValue(reader.id);
        CHECK(graph.value(reader) == 0);
        CHECK(graph.isDirty(reader.id));
        CHECK(runs == 2);
        CHECK(graph.value(reader) == 0);
        CHECK(runs == 2);
        CHECK(!graph.isDirty(reader.id));
    }

    {
        atg::Graph graph;
        auto source = graph.input<int>(graph.root(), 0);
        auto intermediate = graph.rule<int>(graph.root(), [source](atg::Context& c) -> atg::RuleTask {
            co_return co_await c.read(source);
        });
        bool mutate = false;
        auto reader = graph.rule<int>(graph.root(), [&](atg::Context& c) -> atg::RuleTask {
            auto value = co_await c.read(intermediate);
            if (mutate) {
                mutate = false;
                graph.withoutUpdate([&] { graph.set(source, 1); });
            }
            co_return value;
        });
        auto outer = graph.rule<int>(graph.root(), [&](atg::Context&) -> atg::RuleTask {
            co_return graph.stored(reader);
        });
        graph.addInput(outer.id, reader.id, true);
        CHECK(graph.value(outer) == 0);
        mutate = true;
        graph.invalidateValue(reader.id);
        CHECK(graph.value(outer) == 0);
        CHECK(graph.isDirty(reader.id));
        CHECK(graph.isDirty(outer.id));
        CHECK(graph.value(outer) == 1);
        CHECK(!graph.isDirty(outer.id));
    }

}
