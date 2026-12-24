#include "rules/context.h"
#include "tests/check.h"

int main() {
    using namespace atg;

    // 1. Process-wide graphID / contextID pairs and fresh counters
    {
        Graph g1;
        Graph g2;
        CHECK(g1.counter(CounterQueryType::graphID) + 1 == g1.counter(CounterQueryType::contextID));
        CHECK(g2.counter(CounterQueryType::graphID) == g1.counter(CounterQueryType::contextID) + 1);
        CHECK(g2.counter(CounterQueryType::contextID) == g2.counter(CounterQueryType::graphID) + 1);
        CHECK(g1.counter(CounterQueryType::nodes) == 0);
        CHECK(g1.counter(CounterQueryType::createdNodes) == 0);
        CHECK(g1.counter(CounterQueryType::subgraphs) == 0);
        CHECK(g1.counter(CounterQueryType::createdSubgraphs) == 0);
        CHECK(g1.counter(CounterQueryType::transactions) == 0);
        CHECK(g1.counter(CounterQueryType::updates) == 0);
        CHECK(g1.counter(CounterQueryType::changes) == 0);
        CHECK(g1.counter(CounterQueryType::edges) == 0);
        CHECK(g1.counter(CounterQueryType::invalidations) == 0);
        CHECK(g1.counter(CounterQueryType::threadUpdating) == 0);
        CHECK(g1.counter(CounterQueryType::needsUpdate) == 0);
    }

    // 2. Counters for nodes, indirects, subgraphs, transactions, updates, changes, needsUpdate
    {
        Graph g;
        auto sg = g.makeSubgraph();
        CHECK(g.counter(CounterQueryType::subgraphs) == 1);
        CHECK(g.counter(CounterQueryType::createdSubgraphs) == 1);

        auto input = g.input<int>(sg, 10);
        CHECK(g.counter(CounterQueryType::nodes) == 1);
        CHECK(g.counter(CounterQueryType::createdNodes) == 1);
        CHECK(g.counter(CounterQueryType::changes) == 1);

        auto doubled = g.rule<int>(sg, [input](Context& c) -> RuleTask {
            co_return (co_await c.read(input)) * 2;
        });
        auto indirect = g.indirect<int>(sg, doubled);
        // Indirect does not count toward nodes/createdNodes
        CHECK(g.counter(CounterQueryType::nodes) == 2);
        CHECK(g.counter(CounterQueryType::createdNodes) == 2);

        // Reading input is not a transaction
        CHECK(g.value(input) == 10);
        CHECK(g.counter(CounterQueryType::transactions) == 0);

        // setNeedsUpdate / needsUpdate cleared on top-level rule read
        g.setNeedsUpdate();
        CHECK(g.needsUpdate());
        CHECK(g.counter(CounterQueryType::needsUpdate) == 1);
        CHECK(g.counter(CounterQueryType::contextNeedsUpdate) == 1);

        // Reading rule via indirect triggers transaction + update + change, clears needsUpdate
        CHECK(g.value(indirect) == 20);
        CHECK(!g.needsUpdate());
        CHECK(g.counter(CounterQueryType::needsUpdate) == 0);
        CHECK(g.counter(CounterQueryType::transactions) == 1);
        CHECK(g.counter(CounterQueryType::updates) == 1); // doubled; the indirect has nothing to run
        CHECK(g.counter(CounterQueryType::mainThreadUpdates) == 0); // no rule needs the main thread
        CHECK(g.counter(CounterQueryType::changes) == 2); // input init + doubled first value
        CHECK(g.counter(CounterQueryType::edges) >= 1);

        // Writing same value does not bump changes
        g.set(input, 10);
        CHECK(g.counter(CounterQueryType::changes) == 2);

        // Writing new value bumps changes; re-reading bumps transaction + update + change
        g.set(input, 15);
        CHECK(g.counter(CounterQueryType::changes) == 3);
        CHECK(g.value(doubled) == 30);
        CHECK(g.counter(CounterQueryType::transactions) == 2);
        CHECK(g.counter(CounterQueryType::changes) == 4);
        CHECK(g.counter(CounterQueryType::updates) == 2);

        // What is brought up to date before a rule runs is part of its update, also for the first time.
        auto added = g.rule<int>(sg, [input](Context& c) -> RuleTask { co_return co_await c.read(input); });
        auto reader = g.rule<int>(sg, [input](Context& c) -> RuleTask { co_return co_await c.read(input); });
        g.addInput(reader.id, added.id);
        CHECK(g.value(reader) == 15);
        CHECK(g.counter(CounterQueryType::updates) == 3 && g.counter(CounterQueryType::changes) == 6);
        CHECK(!g.isDirty(added.id));

        // A pass is one transaction, if there is something out of date, and an update for each rule.
        g.setFlags(doubled.id, 1);
        g.setFlags(reader.id, 1);
        const auto transactions = g.counter(CounterQueryType::transactions);
        g.updateSubgraph(sg, 1);
        CHECK(g.counter(CounterQueryType::transactions) == transactions);
        g.set(input, 20);
        g.updateSubgraph(sg, 1);
        CHECK(g.counter(CounterQueryType::transactions) == transactions + 1);
        CHECK(g.counter(CounterQueryType::updates) == 5);

        // To move an indirect is a change, and so is to put its first source back, but not to set the one it has.
        const auto changes = g.counter(CounterQueryType::changes);
        g.setSource(indirect.id, input.id);
        CHECK(g.counter(CounterQueryType::changes) == changes + 1);
        g.setSource(indirect.id, input.id);
        CHECK(g.counter(CounterQueryType::changes) == changes + 1);
        g.resetSource(indirect.id);
        CHECK(g.counter(CounterQueryType::changes) == changes + 2);

        // The root has every subgraph, and does not count as a parent.
        const auto below = g.makeSubgraph(sg);
        CHECK(g.parentCount(sg) == 0 && g.parentCount(below) == 1 && g.parent(below, 0) == sg);
        g.addChild(g.root(), below);
        CHECK(g.parentCount(below) == 1 && g.isAncestor(g.root(), below));
        rejects([&] { (void)g.parent(sg, 0); });
        rejects([&] { (void)g.parent(below, 1); });

        auto invalidations = g.counter(CounterQueryType::invalidations);
        CHECK(invalidations > 0); // changing the input dirtied its dependents
        g.invalidate(sg);
        CHECK(g.counter(CounterQueryType::invalidations) == invalidations + 1);
        CHECK(g.counter(CounterQueryType::edges) == 0);
        CHECK(g.counter(CounterQueryType::nodes) == 0);
        CHECK(g.counter(CounterQueryType::createdNodes) == 4);
        CHECK(g.counter(CounterQueryType::subgraphs) == 0);
        CHECK(g.counter(CounterQueryType::createdSubgraphs) == 2);
    }

    // 3. ValueState bits (dirty, pending, valueExists, selfModified)
    {
        Graph g;
        auto a = g.input<int>(g.root(), 5);
        CHECK(g.hasValue(a.id));
        auto sInput = g.valueState(a.id);
        CHECK(hasFlag(sInput, ValueState::valueExists));
        CHECK(!hasFlag(sInput, ValueState::dirty));
        CHECK(!hasFlag(sInput, ValueState::selfModified));

        auto r = g.rule<int>(g.root(), [a](Context& c) -> RuleTask {
            co_return (co_await c.read(a)) + 1;
        });
        auto sBefore = g.valueState(r.id);
        CHECK(hasFlag(sBefore, ValueState::dirty));
        CHECK(hasFlag(sBefore, ValueState::pending));
        CHECK(!hasFlag(sBefore, ValueState::valueExists));

        CHECK(g.value(r) == 6);
        auto sAfter = g.valueState(r.id);
        CHECK(!hasFlag(sAfter, ValueState::dirty));
        CHECK(!hasFlag(sAfter, ValueState::pending));
        CHECK(hasFlag(sAfter, ValueState::valueExists));
        CHECK(!hasFlag(sAfter, ValueState::selfModified));

        g.invalidateValue(r.id);
        auto sInv = g.valueState(r.id);
        CHECK(hasFlag(sInv, ValueState::dirty));
        CHECK(hasFlag(sInv, ValueState::pending));
        CHECK(hasFlag(sInv, ValueState::selfModified));
    }

    // 4. ValueOptions, readChanged, WeakAttribute, OptionalAttribute
    {
        Graph g;
        auto sg = g.makeSubgraph();
        auto src = g.input<int>(sg, 7);
        WeakAttribute<int> weak{src};
        OptionalAttribute<int> opt{src};
        OptionalAttribute<int> emptyOpt;

        CHECK(g.value(weak) == 7);
        CHECK(g.value(opt) == 7);
        CHECK(!g.value(emptyOpt).has_value());

        int runs = 0;
        bool lastChanged = false;
        auto reader = g.rule<int>(g.root(), [&](Context& c) -> RuleTask {
            ++runs;
            auto w = co_await c.readWeak(weak);
            auto o = co_await c.readOptional(emptyOpt);
            if (!w) co_return -1;
            auto ch = co_await c.readChanged(src);
            lastChanged = ch.changed;
            co_return ch.value + (o ? *o : 0);
        });

        CHECK(g.value(reader) == 7);
        CHECK(runs == 1);
        CHECK(lastChanged);

        // Non-dependency read via ValueOptions::incrementGraphVersion
        int noDepRuns = 0;
        auto noDep = g.rule<int>(g.root(), [&](Context& c) -> RuleTask {
            ++noDepRuns;
            co_return co_await c.read(src, ValueOptions::incrementGraphVersion);
        });
        CHECK(g.value(noDep) == 7);
        g.set(src, 8);
        CHECK(g.value(noDep) == 7); // no dependency was recorded
        CHECK(noDepRuns == 1);

        // Reader did record dependency
        CHECK(g.value(reader) == 8);
        CHECK(runs == 2);
        CHECK(lastChanged);

        // Invalidate sg -> weak resolves to nullopt, optional throws on dead target
        g.invalidate(sg);
        CHECK(!g.resolve(weak).has_value());
        CHECK(!g.value(weak).has_value());
        rejects([&] { (void)g.value(opt); });

        // Force reader to re-evaluate with dead weak attribute -> returns -1 cleanly
        g.invalidateValue(reader.id);
        CHECK(g.value(reader) == -1);
    }

    // 5. ObserverId removal, withoutUpdate, threadUpdating, and whole-graph invalidate
    {
        Graph g;
        auto sg = g.makeSubgraph();
        int firedA = 0, firedB = 0;
        auto obsA = g.onInvalidate(sg, [&] { ++firedA; });
        auto obsB = g.onInvalidate(sg, [&] { ++firedB; });
        CHECK(obsA != obsB);
        g.removeObserver(sg, obsA);
        g.invalidate(sg);
        CHECK(firedA == 0);
        CHECK(firedB == 1);

        auto x = g.input<int>(g.root(), 42);
        bool sawUpdating = false;
        bool sawSuspended = false;
        int externalRead = 0;
        auto r = g.rule<int>(g.root(), [&](Context& c) -> RuleTask {
            sawUpdating = g.isUpdating() && g.counter(CounterQueryType::threadUpdating) == 1;
            g.withoutUpdate([&] {
                // Nobody reads, but the update has not ended.
                sawSuspended = !g.isUpdating() && g.counter(CounterQueryType::threadUpdating) == 1;
                externalRead = g.value(x);
            });
            co_return (co_await c.read(x)) + 1;
        });
        CHECK(g.value(r) == 43);
        CHECK(sawUpdating);
        CHECK(sawSuspended);
        CHECK(externalRead == 42);

        int rootObs = 0;
        g.onInvalidate(g.root(), [&] { ++rootObs; });
        g.invalidate();
        CHECK(g.isInvalidated());
        CHECK(rootObs == 1);
        CHECK(g.nodeCount() == 0);
        rejects([&] { (void)g.counter(CounterQueryType::nodes); });
        rejects([&] { (void)g.value(x); });
    }
}
