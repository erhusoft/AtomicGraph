#include "rules/context.h"
#include "tests/check.h"
// Reads on behalf of an attribute that is not the one that runs, and what a cancelled update leaves for later.
namespace {
using namespace atg;

void readsForAnother() {
    Graph g;
    auto root = g.root();
    auto a = g.input<int>(root, 1), b = g.input<int>(root, 1);
    int runs = 0;
    auto r = g.rule<int>(root, [&](Context& c) -> RuleTask { ++runs; co_return co_await c.read(a); });
    const auto changed = [&](Id source) { g.readInput(r.id, source); return Context(g, r.id).hasChanged(source); };
    CHECK(g.value(r) == 1);
    CHECK(!changed(b.id) && !g.isDirty(r.id));
    g.set(b, 2);
    CHECK(g.isDirty(r.id) && changed(b.id));
    CHECK(g.value(r) == 1 && runs == 2);

    // The rule does not read `b`, but it was read for it before that run: it lasts one more, and no longer.
    g.set(b, 3);
    CHECK(g.isDirty(r.id));
    CHECK(g.value(r) == 1 && runs == 3 && g.inputs(r.id).size() == 1);
    g.set(b, 4);
    CHECK(!g.isDirty(r.id));

    // For a reader that is out of date everything new has changed; what it already had, only if it did.
    g.set(a, 3);
    CHECK(changed(b.id) && changed(a.id));
    CHECK(g.value(r) == 3 && !changed(a.id) && !changed(b.id));

    // What is read comes up to date, and the rule that asks does not depend on it.
    int middle = 0;
    auto p = g.rule<int>(root, [&](Context& c) -> RuleTask { ++middle; co_return co_await c.read(b); });
    auto asks = g.rule<int>(root, [&](Context&) -> RuleTask { g.readInput(r.id, p.id); co_return g.stored(p); });
    CHECK(g.value(asks) == 4 && middle == 1);
    g.set(b, 5);
    CHECK(g.isDirty(r.id) && !g.isDirty(asks.id));

    auto view = g.indirect(root, b);
    rejects([&] { g.readInput(view.id, a.id); });
    rejects([&] { g.readInput(r.id, r.id); });
    g.verify();
}

void readsForWhoWaits() {
    // `inner` runs because `outer` needs it, and reads `b` for `outer`, whose rule has not ended.
    Graph g;
    auto root = g.root();
    auto a = g.input<int>(root, 1), b = g.input<int>(root, 1);
    Attribute<int> outer;
    int runs = 0;
    auto inner = g.rule<int>(root, [&](Context& c) -> RuleTask {
        const int v = co_await c.read(a);
        g.readInput(outer.id, b.id);
        co_return v;
    });
    outer = g.rule<int>(root, [&](Context& c) -> RuleTask { ++runs; co_return co_await c.read(inner); });
    CHECK(g.value(outer) == 1);
    g.set(b, 2);
    CHECK(g.isDirty(outer.id) && !g.isDirty(inner.id));
    // This time `inner` does not run, so nobody reads `b`.
    CHECK(g.value(outer) == 1 && runs == 2);
    g.set(b, 3);
    CHECK(!g.isDirty(outer.id));
    g.verify();
}

void whoWaitsForAnUpdate() {
    Graph g;
    auto root = g.root();
    auto a = g.input<int>(root, 1), b = g.input<int>(root, 1);
    int told = 0;
    g.defaultContext().setUpdateCallback([&] { ++told; });
    auto r = g.rule<int>(root, [&](Context& c) -> RuleTask { co_return co_await c.read(a); });
    // There is nothing to run for an input, unless the reader is up to date and does not have it yet.
    g.defaultContext().setNeedsUpdate();
    g.readInput(r.id, b.id);
    CHECK(told == 0);
    CHECK(g.value(r) == 1 && told == 1);
    g.defaultContext().setNeedsUpdate();
    g.readInput(r.id, b.id);
    CHECK(told == 1);
}

void cancelledBeforeItRuns() {
    Graph g;
    auto root = g.root();
    auto a = g.input<int>(root, 1);
    bool cancels = false;
    int extra = 0, runs = 0;
    auto p = g.rule<int>(root, [&](Context& c) -> RuleTask {
        if (cancels) g.cancelUpdate();
        co_return (co_await c.read(a)) / 10;
    });
    auto r = g.rule<int>(root, [&](Context& c) -> RuleTask { ++runs; co_return (co_await c.read(p)) + extra; });
    CHECK(g.value(r) == 0);

    // It was invalidated: it still has to run, though its input gives the same.
    extra = 5; cancels = true;
    g.set(a, 2); g.invalidateValue(r.id);
    CHECK(g.value(r) == 0 && runs == 1);
    cancels = false;
    CHECK(g.value(r) == 5 && runs == 2);

    // One without a value runs in spite of it, and once more later.
    int first = 0;
    auto fresh = g.rule<int>(root, [&](Context&) -> RuleTask { ++first; co_return 9; });
    g.addInput(fresh.id, p.id);
    cancels = true;
    g.set(a, 3);
    CHECK(g.value(fresh) == 9 && first == 1 && g.isDirty(fresh.id));
    g.verify();
}

void readsOfACancelledRun() {
    Graph g;
    auto root = g.root();
    auto a = g.input<int>(root, 1), b = g.input<int>(root, 1);
    bool cancels = false;
    auto r = g.rule<int>(root, [&](Context& c) -> RuleTask {
        if (cancels) { const int v = co_await c.read(b); g.cancelUpdate(); co_return v; }
        co_return co_await c.read(a);
    });
    g.value(r);
    cancels = true;
    g.set(a, 2);
    g.value(r);
    cancels = false;
    // The next run does not read `b`, but the cancelled one did and it had not ended.
    CHECK(g.value(r) == 2 && g.inputs(r.id).size() == 2);
    g.set(a, 3);
    CHECK(g.value(r) == 3 && g.inputs(r.id).size() == 1);
}
}

int main() {
    readsForAnother();
    readsForWhoWaits();
    whoWaitsForAnUpdate();
    cancelledBeforeItRuns();
    readsOfACancelledRun();
}
