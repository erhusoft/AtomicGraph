#include "rules/context.h"
#include "tests/check.h"
#include <chrono>
#include <cstddef>
#include <string>

// Parity scenarios adapted from the Compute project's test suites
// (github.com/jcmosc/Compute, MIT license), which run the same suites against
// Apple AttributeGraph. Scenarios verified against native AttributeGraph on
// macOS 15.8 (private framework probe): StatefulRuleTests, SubgraphUpdateTests,
// WeakAttributeTests, IndirectAttributeTests.
namespace {
// Number of body runs of a stateful rule, mirroring Compute's `updates` counter.
struct UpdatesCounter {
    int value = 0;
};
}

int main() {
    // 1. StatefulRuleTests.ValueTests: a rule created with an initial value is up to
    //    date with that value; its body runs only after invalidateValue (native).
    {
        atg::Graph g;
        auto sg = g.makeSubgraph(g.root());
        int updates = 0;
        auto attribute = g.stateful<std::string>(sg, [&](atg::Context&) -> atg::RuleTask {
            ++updates;
            co_return "computed-" + std::to_string(updates);
        }, std::string("initial"));
        CHECK(g.value(attribute) == "initial");
        CHECK(updates == 0);
        g.invalidateValue(attribute.id);
        CHECK(g.value(attribute) == "computed-1");
        CHECK(updates == 1);
    }

    // 2. StatefulRuleTests.InputTests: a derived rule reads the upstream initial value
    //    without running the upstream body; the dependency is still recorded.
    {
        atg::Graph g;
        auto sg = g.makeSubgraph(g.root());
        int sourceUpdates = 0, derivedUpdates = 0;
        auto source = g.stateful<std::string>(sg, [&](atg::Context&) -> atg::RuleTask {
            ++sourceUpdates;
            co_return "source-" + std::to_string(sourceUpdates);
        }, std::string("source-initial"));
        auto derived = g.stateful<std::string>(sg, [&](atg::Context& c) -> atg::RuleTask {
            auto input = co_await c.read(source);
            ++derivedUpdates;
            co_return "derived(" + input + ")-" + std::to_string(derivedUpdates);
        });
        CHECK(g.value(derived) == "derived(source-initial)-1");
        CHECK(sourceUpdates == 0);
        CHECK(derivedUpdates == 1);
        g.invalidateValue(source.id);
        CHECK(g.value(derived) == "derived(source-1)-2");
        CHECK(sourceUpdates == 1);
    }

    // 3. StatefulRuleTests.ValueTests.invalidateValue on a rule without an initial
    //    value still runs the body on the next read.
    {
        atg::Graph g;
        auto attribute = g.stateful<std::string>(g.root(), [](atg::Context&) -> atg::RuleTask {
            co_return std::string("computed");
        });
        g.invalidateValue(attribute.id);
        CHECK(g.value(attribute) == "computed");
    }

    // 4. SubgraphUpdateTests: invalidating a sibling from inside a rule body during a
    //    subgraph update pass re-evaluates both attributes in the same pass (native).
    {
        atg::Graph g;
        auto sg = g.makeSubgraph(g.root());
        int ruleARuns = 0, ruleBRuns = 0;
        auto attributeA = g.rule<int>(sg, [&](atg::Context&) -> atg::RuleTask {
            ++ruleARuns;
            co_return ruleARuns;
        });
        auto attributeB = g.rule<int>(sg, [&](atg::Context&) -> atg::RuleTask {
            ++ruleBRuns;
            if (ruleBRuns > 1) g.invalidateValue(attributeA.id);
            co_return ruleBRuns;
        });
        g.setFlags(attributeA.id, 1);
        g.setFlags(attributeB.id, 1);

        CHECK(g.value(attributeA) == 1);
        CHECK(g.value(attributeB) == 1);
        CHECK(!g.isDirty(attributeA.id));
        CHECK(!g.isDirty(attributeB.id));

        g.invalidateValue(attributeB.id);
        CHECK(!g.isDirty(attributeA.id));
        CHECK(g.isDirty(attributeB.id));
        CHECK(g.isDirtySubgraph(sg, 1));

        g.updateSubgraph(sg, 1);
        CHECK(g.value(attributeA) == 2);
        CHECK(g.value(attributeB) == 2);
        CHECK(!g.isDirty(attributeA.id));
        CHECK(!g.isDirty(attributeB.id));
        CHECK(!g.isDirtySubgraph(sg, 1));
    }

    // 5. SubgraphUpdateTests: a subgraph update with 64 children (beyond inline
    //    capacity) keeps children valid and re-evaluates their flagged attributes.
    {
        atg::Graph g;
        auto parent = g.makeSubgraph(g.root());
        std::vector<atg::Id> children;
        std::vector<atg::Attribute<int>> attributes;
        int runs = 0;
        for (int i = 0; i < 64; ++i) {
            auto child = g.makeSubgraph(parent);
            children.push_back(child);
            auto attribute = g.rule<int>(child, [&](atg::Context&) -> atg::RuleTask {
                ++runs;
                co_return runs;
            });
            g.setFlags(attribute.id, 1);
            attributes.push_back(attribute);
        }
        for (int expectedRunBase = 0; expectedRunBase < 3; ++expectedRunBase) {
            for (const auto& attribute : attributes) g.invalidateValue(attribute.id);
            g.updateSubgraph(parent, 1);
            for (const auto& child : children) CHECK(g.isValid(child));
            for (const auto& attribute : attributes) CHECK(g.value(attribute) > 0);
        }
        CHECK(runs == 64 * 3);
    }

    // 6. WeakAttributeTests: invalidating the owning subgraph nils a weak attribute.
    {
        atg::Graph g;
        auto outer = g.makeSubgraph(g.root());
        auto inner = g.makeSubgraph(outer);
        auto attribute = g.input<int>(inner, 0);
        atg::WeakAttribute<int> weak{attribute};
        CHECK(g.resolve(weak).has_value());
        g.invalidate(inner);
        CHECK(!g.resolve(weak).has_value());
    }

    // 7. IndirectAttributeTests.SourceTests: setSource / resetSource change which
    //    attribute backs the indirect; the previous source is no longer referenced.
    {
        atg::Graph g;
        auto sg = g.makeSubgraph(g.root());
        auto source1 = g.input<int>(sg, 1);
        auto source2 = g.input<int>(sg, 2);
        auto indirect = g.indirect<int>(sg, source1);
        CHECK(g.source(indirect.id) == source1.id);
        CHECK(g.value(indirect) == 1);
        g.setSource(indirect.id, source2.id);
        CHECK(g.source(indirect.id) == source2.id);
        CHECK(g.value(indirect) == 2);
        g.resetSource(indirect.id);
        CHECK(g.source(indirect.id) == source1.id);
        CHECK(g.value(indirect) == 1);
    }

    // 8. SubgraphLifecycleTests: live subgraph counter decreases on invalidate while
    //    the created counter keeps its high-water mark.
    {
        atg::Graph g;
        CHECK(g.counter(atg::CounterQueryType::subgraphs) == 0);
        CHECK(g.counter(atg::CounterQueryType::createdSubgraphs) == 0);
        auto sg = g.makeSubgraph(g.root());
        CHECK(g.counter(atg::CounterQueryType::subgraphs) == 1);
        CHECK(g.counter(atg::CounterQueryType::createdSubgraphs) == 1);
        g.invalidate(sg);
        CHECK(g.counter(atg::CounterQueryType::subgraphs) == 0);
        CHECK(g.counter(atg::CounterQueryType::createdSubgraphs) == 1);
    }

    // 9. AttributeSearchTests: breadth-first search over dependency edges, resolving
    //    projections and indirects to their backing attribute before visiting.
    {
        atg::Graph g;
        auto sg = g.makeSubgraph(g.root());
        auto attribute = g.input<int>(sg, 1);
        auto input = g.input<int>(sg, 2);
        g.addInput(attribute.id, input.id);

        int visitCount = 0;
        bool found = g.breadthFirstSearch(attribute.id, atg::searchInputs, [&](atg::Id candidate) {
            ++visitCount;
            return candidate == input.id;
        });
        CHECK(visitCount == 2);
        CHECK(found);

        // No match returns false and still visits the root and its input.
        auto unrelated = g.input<int>(sg, 3);
        visitCount = 0;
        found = g.breadthFirstSearch(attribute.id, atg::searchInputs | atg::searchOutputs,
                                     [&](atg::Id candidate) { ++visitCount; return candidate == unrelated.id; });
        CHECK(visitCount == 2);
        CHECK(!found);

        // A search that never matches visits every reachable attribute once.
        visitCount = 0;
        found = g.breadthFirstSearch(attribute.id, atg::searchInputs, [&](atg::Id) {
            ++visitCount;
            return false;
        });
        CHECK(visitCount == 2);
        CHECK(!found);

        // An isolated attribute visits only itself.
        visitCount = 0;
        found = g.breadthFirstSearch(unrelated.id, atg::searchInputs | atg::searchOutputs, [&](atg::Id) {
            ++visitCount;
            return false;
        });
        CHECK(visitCount == 1);
        CHECK(!found);
    }

    // 10. AttributeSearchTests: offset projections and indirect attributes resolve to
    //     their backing attribute before being visited.
    {
        atg::Graph g;
        auto sg = g.makeSubgraph(g.root());
        struct Pair {
            std::uint32_t first, second;
            bool operator==(const Pair&) const = default;
        };
        auto source = g.input<Pair>(sg, Pair{1, 2});
        auto offset = g.offset<Pair, std::uint32_t>(sg, source, offsetof(Pair, second));
        auto destination = g.input<std::uint32_t>(sg, 0);
        g.addInput(destination.id, offset.id);

        std::vector<atg::Id> visited;
        g.breadthFirstSearch(destination.id, atg::searchInputs, [&](atg::Id candidate) {
            visited.push_back(candidate);
            return false;
        });
        CHECK(visited.size() == 2);
        CHECK(visited[0] == destination.id);
        CHECK(visited[1] == source.id);

        auto indirectSource = g.input<int>(sg, 1);
        auto indirect = g.indirect<int>(sg, indirectSource);
        auto indirectReader = g.input<int>(sg, 0);
        g.addInput(indirectReader.id, indirect.id);
        visited.clear();
        g.breadthFirstSearch(indirectReader.id, atg::searchInputs, [&](atg::Id candidate) {
            visited.push_back(candidate);
            return false;
        });
        CHECK(visited.size() == 2);
        CHECK(visited[0] == indirectReader.id);
        CHECK(visited[1] == indirectSource.id);
    }

    // 11. AttributeSearchTests: cycles visit each attribute exactly once, starting at
    //     the root.
    {
        atg::Graph g;
        auto sg = g.makeSubgraph(g.root());
        auto a = g.input<int>(sg, 1);
        auto b = g.input<int>(sg, 2);
        g.addInput(a.id, b.id);
        std::vector<atg::Id> visited;
        g.breadthFirstSearch(a.id, atg::searchInputs, [&](atg::Id candidate) {
            visited.push_back(candidate);
            return false;
        });
        CHECK((visited == std::vector<atg::Id>{a.id, b.id}));

        g.addInput(b.id, a.id); // a <- b <- a
        visited.clear();
        bool found = g.breadthFirstSearch(a.id, atg::searchInputs, [&](atg::Id candidate) {
            visited.push_back(candidate);
            return false;
        });
        CHECK(!found);
        CHECK((visited == std::vector<atg::Id>{a.id, b.id}));
    }

    // 12. IndirectAttributeTests: redirecting an indirect changes which source the
    //     search reaches.
    {
        atg::Graph g;
        auto sg = g.makeSubgraph(g.root());
        auto source1 = g.input<int>(sg, 1);
        auto source2 = g.input<int>(sg, 2);
        auto indirect = g.indirect<int>(sg, source1);
        auto reaches = [&](atg::Id target) {
            return g.breadthFirstSearch(indirect.id, atg::searchInputs,
                                        [target](atg::Id candidate) { return candidate == target; });
        };
        CHECK(reaches(source1.id));
        CHECK(!reaches(source2.id));
        g.setSource(indirect.id, source2.id);
        CHECK(!reaches(source1.id));
        CHECK(reaches(source2.id));
        g.resetSource(indirect.id);
        CHECK(reaches(source1.id));
        CHECK(!reaches(source2.id));
    }

    // 13. PartialComparisonTests.memberUsesItsEqualityImplementation: a projected member
    //     compares with its own equality implementation, not raw bytes; a change that is
    //     equal under that implementation cuts the update.
    {
        atg::Graph g;
        auto sg = g.makeSubgraph(g.root());
        struct Triple {
            std::uint32_t first;
            std::uint32_t second;
            std::uint32_t third;
            bool operator==(const Triple&) const = default;
        };
        auto source = g.input<Triple>(sg, Triple{0, 0, 0});
        auto member = g.offset<Triple, std::uint32_t>(sg, source, offsetof(Triple, second));
        g.setComparator(member, [](std::uint32_t lhs, std::uint32_t rhs) {
            return lhs % 2 == rhs % 2;
        });
        int updates = 0;
        auto reader = g.stateful<std::uint32_t>(sg, [&](atg::Context& c) -> atg::RuleTask {
            auto value = co_await c.read(member);
            ++updates;
            co_return value;
        });
        CHECK(g.value(reader) == 0);
        CHECK(updates == 1);

        g.set(source, Triple{1, 2, 0}); // Even stays even: the member comparison cuts.
        CHECK(g.value(reader) == 0);
        CHECK(updates == 1);

        g.set(source, Triple{1, 3, 0}); // Odd differs from even: the reader runs again.
        CHECK(g.value(reader) == 3);
        CHECK(updates == 2);
    }

    // 14. PartialComparisonTests.byteComparisonStaysWithinTheMember: changing a neighbor
    //     field never re-runs a projection reader; changing the projected byte does.
    {
        atg::Graph g;
        auto sg = g.makeSubgraph(g.root());
        struct Triple {
            std::uint32_t first;
            std::uint32_t second;
            std::uint32_t third;
            bool operator==(const Triple&) const = default;
        };
        auto source = g.input<Triple>(sg, Triple{0, 1, 2});
        auto member = g.offset<Triple, std::uint32_t>(sg, source, offsetof(Triple, second));
        int updates = 0;
        auto reader = g.stateful<std::uint32_t>(sg, [&](atg::Context& c) -> atg::RuleTask {
            auto value = co_await c.read(member);
            ++updates;
            co_return value;
        });
        CHECK(g.value(reader) == 1);
        CHECK(updates == 1);

        g.set(source, Triple{0, 1, 3}); // The third field is outside the projection.
        CHECK(g.value(reader) == 1);
        CHECK(updates == 1);

        g.set(source, Triple{0, 4, 3}); // The projected field changed.
        CHECK(g.value(reader) == 4);
        CHECK(updates == 2);
    }

    // 15. TracingGraphInvalidationTests: a graph-context invalidation callback receives
    //     the invalidated source attribute, fires once per context crossing, and does
    //     not fire for same-context invalidations or readers without outputs (native).
    {
        atg::Graph g;
        auto& def = g.defaultContext();
        auto shared = g.makeSharedContext();
        auto sgInput = def.makeSubgraph();
        auto sgOutput = shared->makeSubgraph();

        auto input = g.input<int>(sgInput, 1);
        int ruleRuns = 0;
        auto mid = g.rule<int>(sgOutput, [&](atg::Context& c) -> atg::RuleTask {
            ++ruleRuns;
            co_return (co_await c.read(input)) + 1;
        });
        auto leaf = g.rule<int>(sgOutput, [mid](atg::Context& c) -> atg::RuleTask {
            co_return (co_await c.read(mid)) + 1;
        });

        int callbackCount = 0;
        atg::Id payload;
        shared->setInvalidationCallback([&](atg::Id id) {
            ++callbackCount;
            payload = id;
        });

        CHECK(g.value(leaf) == 3);
        g.set(input, 2);
        CHECK(g.value(leaf) == 4);
        // One crossing: the callback sees the invalidated input, not the readers.
        CHECK(callbackCount == 1);
        CHECK(payload == input.id);

        // A same-context chain invalidation does not notify the shared context again.
        callbackCount = 0;
        g.invalidateValue(mid.id);
        CHECK(g.value(leaf) == 4);
        CHECK(ruleRuns == 3); // The body ran again but its value was equal, cutting `leaf`.
        CHECK(callbackCount == 0);
    }

    // 16. TracingNodeLifecycleTests: disconnecting a removed subgraph traces one edge
    //     removal per surviving reader; nodes invalidated together trace none.
    {
        atg::Graph g;
        auto doomed = g.makeSubgraph(g.root());
        auto input = g.input<int>(doomed, 1);
        auto reader = g.rule<int>(g.root(), [input](atg::Context& c) -> atg::RuleTask {
            co_return (co_await c.read(input)) + 1;
        });
        CHECK(g.value(reader) == 2);
        std::vector<atg::Id> removed;
        auto trace = g.addTrace([&](const atg::TraceEvent& event) {
            if (event.kind == atg::TraceEventKind::removeEdge && event.primary == reader.id)
                removed.push_back(event.secondary);
        });
        g.invalidate(doomed);
        g.removeTrace(trace);
        CHECK((removed == std::vector<atg::Id>{input.id}));
        CHECK(g.value(reader) == 2); // The reader keeps its cached value.

        // Both endpoints invalidated together: no removals.
        atg::Graph same;
        auto together = same.makeSubgraph(same.root());
        auto inner = same.input<int>(together, 1);
        auto innerReader = same.rule<int>(together, [inner](atg::Context& c) -> atg::RuleTask {
            co_return (co_await c.read(inner)) + 1;
        });
        CHECK(same.value(innerReader) == 2);
        removed.clear();
        trace = same.addTrace([&](const atg::TraceEvent& event) {
            if (event.kind == atg::TraceEventKind::removeEdge) removed.push_back(event.secondary);
        });
        same.invalidate(together);
        same.removeTrace(trace);
        CHECK(removed.empty());
    }

    // 17. TracingNodeLifecycleTests: removing a reader's inputs reports them in reverse
    //     insertion order (last added first).
    {
        atg::Graph g;
        auto doomed = g.makeSubgraph(g.root());
        auto input1 = g.input<int>(doomed, 1);
        auto input2 = g.input<int>(doomed, 2);
        auto destination = g.input<int>(g.root(), 0);
        g.addInput(destination.id, input1.id);
        g.addInput(destination.id, input2.id);
        std::vector<atg::Id> removed;
        auto trace = g.addTrace([&](const atg::TraceEvent& event) {
            if (event.kind == atg::TraceEventKind::removeEdge && event.primary == destination.id)
                removed.push_back(event.secondary);
        });
        g.invalidate(doomed);
        g.removeTrace(trace);
        CHECK((removed == std::vector<atg::Id>{input2.id, input1.id}));
    }

    // 18. TracingNodeLifecycleTests: a body that stops referencing an input prunes the
    //     edge with a removal trace; an always edge survives the same update unpruned.
    {
        atg::Graph g;
        auto sg = g.makeSubgraph(g.root());
        auto source = g.input<int>(sg, 5);
        bool readDependency = true;
        auto reader = g.rule<int>(sg, [&](atg::Context& c) -> atg::RuleTask {
            if (readDependency) co_return (co_await c.read(source)) + 1;
            co_return 0;
        });
        CHECK(g.value(reader) == 6);
        std::vector<atg::Id> removed;
        auto trace = g.addTrace([&](const atg::TraceEvent& event) {
            if (event.kind == atg::TraceEventKind::removeEdge && event.primary == reader.id)
                removed.push_back(event.secondary);
        });
        readDependency = false;
        g.invalidateValue(reader.id);
        CHECK(g.value(reader) == 0);
        CHECK((removed == std::vector<atg::Id>{source.id}));
        g.removeTrace(trace);

        // An always edge between the reader and its source is not pruned when the body
        // stops reading the source.
        atg::Graph always;
        auto alwaysSource = always.input<int>(always.root(), 5);
        bool alwaysReads = true;
        int alwaysRuns = 0;
        auto alwaysReader = always.rule<int>(always.root(), [&](atg::Context& c) -> atg::RuleTask {
            ++alwaysRuns;
            if (alwaysReads) co_return (co_await c.read(alwaysSource)) + 1;
            co_return 0;
        });
        always.addInput(alwaysReader.id, alwaysSource.id, true);
        CHECK(always.value(alwaysReader) == 6);
        removed.clear();
        trace = always.addTrace([&](const atg::TraceEvent& event) {
            if (event.kind == atg::TraceEventKind::removeEdge && event.primary == alwaysReader.id)
                removed.push_back(event.secondary);
        });
        alwaysReads = false;
        always.invalidateValue(alwaysReader.id);
        CHECK(always.value(alwaysReader) == 0);
        // What it read was another input, which goes. The one that was given for good is still there.
        CHECK(removed == std::vector<atg::Id>{alwaysSource.id});
        CHECK(always.inputs(alwaysReader.id) == std::vector<atg::Id>{alwaysSource.id});
        always.removeTrace(trace);
    }

    // 19. GraphDeadlineTests: withDeadline scopes and restores the previous deadline.
    {
        atg::Graph g;
        (void)g.input<int>(g.root(), 1);
        CHECK(!g.hasDeadlinePassed());
        const auto future = std::chrono::steady_clock::now() + std::chrono::seconds(60);
        const auto past = std::chrono::steady_clock::now() - std::chrono::milliseconds(10);
        g.withDeadline(past, [&] {
            CHECK(g.hasDeadlinePassed());
            g.withDeadline(future, [&] {
                CHECK(!g.hasDeadlinePassed()); // The inner deadline takes effect.
            });
            CHECK(g.hasDeadlinePassed()); // The outer deadline is restored.
        });
        CHECK(!g.hasDeadlinePassed()); // The previous (absent) deadline is restored.
    }

    // 20. TracingUpdateTests: update events report whether a value was committed; an
    //     equal recompute and a cancelled update both report no change.
    {
        atg::Graph g;
        auto sg = g.makeSubgraph(g.root());
        auto constant = g.rule<int>(sg, [](atg::Context&) -> atg::RuleTask { co_return 42; });
        CHECK(g.value(constant) == 42);
        std::vector<bool> changed;
        auto trace = g.addTrace([&](const atg::TraceEvent& event) {
            if (event.kind == atg::TraceEventKind::updateAttribute && event.primary == constant.id)
                changed.push_back(event.changed);
        });
        g.invalidateValue(constant.id);
        CHECK(g.value(constant) == 42); // Recomputed to an equal value: no change.
        g.invalidateValue(constant.id);
        g.setNeedsUpdate();
        CHECK(g.value(constant) == 42);
        g.removeTrace(trace);
        CHECK((changed == std::vector<bool>{false, false}));

        // A cancelled update leaves the reader dirty and reports no change: the cancel
        // happens in an indirect's dependency during the reader's prefetch (native).
        auto source = g.input<int>(sg, 42);
        auto indirect = g.indirect<int>(sg, source);
        auto depTrigger = g.input<int>(sg, 0);
        bool cancel = false;
        auto dependency = g.rule<int>(sg, [&](atg::Context& c) -> atg::RuleTask {
            (void)(co_await c.read(depTrigger));
            if (cancel) g.cancelUpdate();
            co_return 0;
        });
        g.setDependency(indirect.id, dependency.id);
        auto reader = g.rule<int>(sg, [indirect](atg::Context& c) -> atg::RuleTask {
            co_return (co_await c.read(indirect)) + 1;
        });
        CHECK(g.value(reader) == 43);
        changed.clear();
        trace = g.addTrace([&](const atg::TraceEvent& event) {
            if (event.kind == atg::TraceEventKind::updateAttribute && event.primary == reader.id)
                changed.push_back(event.changed);
        });
        g.set(source, 50);
        g.set(depTrigger, 1);
        cancel = true;
        g.prefetchValue(reader.id); // Aborted by the cancelled dependency update.
        CHECK(g.value(reader) == 43); // The previous value is preserved.
        CHECK(g.isDirty(reader.id));
        cancel = false;
        CHECK(g.value(reader) == 51);
        g.removeTrace(trace);
        // No reader update reports a committed change until the real commit; depending
        // on internal frame timing the aborted attempt may emit a no-change event or none.
        CHECK(!changed.empty());
        for (std::size_t i = 0; i + 1 < changed.size(); ++i) CHECK(changed[i] == false);
        CHECK(changed.back() == true);
    }

    return 0;
}
