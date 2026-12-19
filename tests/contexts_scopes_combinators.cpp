#include "rules/context.h"
#include "tests/check.h"
#include <string>
#include <vector>

struct Person {
    std::string name;
    int age = 0;
    bool operator==(const Person&) const = default;
};

int main() {
    using namespace atg;

    // 1. GraphContext & shared contexts
    {
        Graph g;
        auto& def = g.defaultContext();
        auto shared = g.makeSharedContext();
        CHECK(def.graphID() == shared->graphID());
        CHECK(def.contextID() == def.graphID() + 1);
        CHECK(shared->contextID() == def.contextID() + 1);
        CHECK(shared->subgraphContext() != def.subgraphContext());

        int userToken = 123;
        shared->setUserContext(&userToken);
        CHECK(shared->userContext() == &userToken);

        auto sgA = def.makeSubgraph();
        auto sgB = shared->makeSubgraph();

        auto inputA = g.input<int>(sgA, 5);
        bool defSawUpdating = false, sharedSawUpdating = false, defSawThreadUpdating = false;
        auto midB = g.rule<int>(sgB, [&](Context& c) -> RuleTask {
            defSawUpdating = def.counter(CounterQueryType::contextThreadUpdating) == 1;
            sharedSawUpdating = shared->counter(CounterQueryType::contextThreadUpdating) == 1;
            defSawThreadUpdating = def.counter(CounterQueryType::threadUpdating) == 1;
            co_return (co_await c.read(inputA)) * 3;
        });
        auto leafB = g.rule<int>(sgB, [midB](Context& c) -> RuleTask {
            co_return (co_await c.read(midB)) + 1;
        });

        int updateCbCount = 0;
        shared->setUpdateCallback([&] { ++updateCbCount; });
        shared->setNeedsUpdate();
        CHECK(shared->counter(CounterQueryType::contextNeedsUpdate) == 1);
        CHECK(def.counter(CounterQueryType::contextNeedsUpdate) == 0);
        CHECK(def.counter(CounterQueryType::needsUpdate) == 1);

        CHECK(g.value(leafB) == 16);
        CHECK(updateCbCount == 1);
        CHECK(shared->counter(CounterQueryType::contextNeedsUpdate) == 0);
        CHECK(def.counter(CounterQueryType::needsUpdate) == 0);
        CHECK(!defSawUpdating);
        CHECK(sharedSawUpdating);
        CHECK(defSawThreadUpdating);

        // Cross-context invalidation callback: receives the invalidated source attribute
        // (native AttributeGraph behavior), not the dirtied reader.
        Id notified;
        shared->setInvalidationCallback([&](Id id) { notified = id; });
        g.set(inputA, 6);
        CHECK(notified == inputA.id);

        // Invalidating shared context frees only sgB, leaving sgA alive
        shared->invalidate();
        CHECK(shared->isInvalidated());
        CHECK(!g.isLive(sgB));
        CHECK(g.isLive(sgA));
        CHECK(g.value(inputA) == 6);
    }

    {
        Graph g;
        auto& first = g.defaultContext();
        auto second = g.makeSharedContext();
        auto third = g.makeSharedContext();
        std::vector<int> calls;
        first.setUpdateCallback([&] { calls.push_back(1); });
        second->setUpdateCallback([&] { calls.push_back(2); });
        third->setUpdateCallback([&] { calls.push_back(3); });
        auto drain = [&] {
            third->setNeedsUpdate();
            first.setNeedsUpdate();
            second->setNeedsUpdate();
            g.drainUpdateCallbacks();
        };
        drain();
        CHECK((calls == std::vector<int>{1, 2, 3}));

        calls.clear();
        first.setUpdateCallbackOrderKey(1);
        third->setUpdateCallbackOrderKey(0);
        drain();
        CHECK((calls == std::vector<int>{3, 1, 2}));
    }

    // 2. Subgraph::current & withCurrent & SubgraphLease
    {
        Graph g;
        CHECK(!Graph::currentSubgraph());
        rejects([&] { (void)g.input<int>(1); });

        Id leasedId;
        {
            SubgraphLease lease(g);
            leasedId = lease.id();
            CHECK(g.isLive(leasedId));
            auto inner = g.makeSubgraph(leasedId);

            g.withCurrent(leasedId, [&] {
                CHECK(Graph::currentSubgraph() == leasedId);
                auto a = g.input<int>(10);
                CHECK(g.owner(a.id) == leasedId);
                g.withCurrent(inner, [&] {
                    CHECK(Graph::currentSubgraph() == inner);
                    auto b = g.rule<int>([a](Context& c) -> RuleTask {
                        co_return (co_await c.read(a)) + 5;
                    });
                    CHECK(g.owner(b.id) == inner);
                    CHECK(g.value(b) == 15);
                });
                CHECK(Graph::currentSubgraph() == leasedId);
            });
            CHECK(!Graph::currentSubgraph());
        }
        // Lease destroyed -> subgraph and children invalidated
        CHECK(!g.isLive(leasedId));

        // Release detaches ownership
        Id releasedId;
        {
            SubgraphLease lease(g);
            releasedId = lease.release();
        }
        CHECK(g.isLive(releasedId));

        // setCurrentSubgraph becomes empty if invalidated
        g.setCurrentSubgraph(releasedId);
        CHECK(Graph::currentSubgraph() == releasedId);
        g.invalidate(releasedId);
        CHECK(!Graph::currentSubgraph());
    }

    // 3. External, Focus (member pointer & projection), and Map with equality cut
    {
        Graph g;
        auto sg = g.makeSubgraph();
        g.withCurrent(sg, [&] {
            auto ext = g.external<Person>();
            CHECK(!g.hasValue(ext.id));
            rejects([&] { (void)g.value(ext); });

            g.set(ext, Person{"Ada", 36});
            CHECK(g.hasValue(ext.id));
            CHECK(g.value(ext).name == "Ada");

            auto age = g.focus(ext, &Person::age);
            auto isAdult = g.map(age, [](int a) { return a >= 18; });

            int downstreamRuns = 0;
            auto label = g.rule<std::string>([&](Context& c) -> RuleTask {
                ++downstreamRuns;
                co_return (co_await c.read(isAdult)) ? std::string("adult") : std::string("minor");
            });

            CHECK(g.value(age) == 36);
            CHECK(g.value(label) == "adult");
            CHECK(downstreamRuns == 1);

            // Change only name -> Focus cuts age, Map and label do not re-run
            g.set(ext, Person{"Grace", 36});
            CHECK(g.value(label) == "adult");
            CHECK(downstreamRuns == 1);

            // Change age to 40 -> Focus updates age, Map cuts isAdult (still true), label does not re-run
            g.set(ext, Person{"Grace", 40});
            CHECK(g.value(age) == 40);
            CHECK(g.value(label) == "adult");
            CHECK(downstreamRuns == 1);

            // Change age to 15 -> Map changes isAdult to false -> label re-runs
            g.set(ext, Person{"Grace", 15});
            CHECK(g.value(label) == "minor");
            CHECK(downstreamRuns == 2);

            // Lambda projection focus
            auto initial = g.focus(ext, [](const Person& p) { return p.name.empty() ? '?' : p.name[0]; });
            CHECK(g.value(initial) == 'G');
        });
    }
    {
        atg::Graph graph;
        auto input = graph.external<int>(graph.root());
        CHECK(graph.isDirty(input.id));
        graph.set(input, 9);
        CHECK(static_cast<int>(graph.valueState(input.id)) == 11);
        CHECK(graph.isDirty(input.id));
        CHECK(graph.value(input) == 9);
        auto reader = graph.rule<int>(graph.root(), [input](atg::Context& c) -> atg::RuleTask {
            co_return co_await c.read(input);
        });
        CHECK(graph.value(reader) == 9);
        CHECK(!graph.isDirty(input.id));
    }
    {
        atg::Graph graph;
        auto input = graph.input<int>(graph.root(), 5);
        int runs = 0;
        graph.addTrace([&](const atg::TraceEvent& event) {
            if (event.primary == input.id && event.kind == atg::TraceEventKind::beginUpdateAttribute) ++runs;
        });
        graph.invalidateValue(input.id);
        graph.prefetchValue(input.id);
        CHECK(runs == 0);
    }
    {
        atg::Graph graph;
        auto child = graph.makeSubgraph();
        auto rule = graph.rule<int>(child, [](atg::Context&) -> atg::RuleTask { co_return 3; });
        graph.setFlags(rule.id, 2);
        graph.updateSubgraph(child, 2);
        CHECK(!graph.isDirtySubgraph(child, 2));
        int dirtied = 0;
        graph.addTrace([&](const atg::TraceEvent& event) {
            if (event.kind == atg::TraceEventKind::markDirty && event.primary == rule.id && event.changed)
                ++dirtied;
        });
        graph.mutateBody(rule.id, [](std::any&) {});
        CHECK(dirtied == 1);
        CHECK(graph.isDirtySubgraph(child, 2));
        graph.mutateBody(rule.id, [](std::any&) {});
        CHECK(dirtied == 1);
        graph.updateSubgraph(child, 2);
        CHECK(!graph.isDirtySubgraph(child, 2));
        CHECK(graph.value(rule) == 3);
    }

}
