// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  suspended_update.cpp
//
// Leaving an update aside only stops recording who reads. The update has not ended: what waits for its end still
// waits, however many others run meanwhile, and cancelling one of those reaches the rule outside.
#include "rules/context.h"
#include "tests/check.h"
#include <string>
#include <vector>

using namespace atg;

namespace {
/// A subgraph that a rule invalidates while its update is left aside, around the read of another rule.
void teardownWaits() {
    Graph g;
    const auto root = g.root();
    const auto doomed = g.makeSubgraph(root), child = g.makeSubgraph(doomed);
    const auto x = g.input<int>(root, 1), inside = g.input<int>(child, 7);
    std::vector<std::string> log;
    g.onInvalidate(doomed, [&] { log.push_back("gone"); });
    const auto other = g.rule<int>(root, [&](Context& c) -> RuleTask {
        log.push_back("other");
        co_return co_await c.read(x);
    });
    const auto r = g.rule<int>(root, [&](Context& c) -> RuleTask {
        const int v = co_await c.read(x);
        const auto token = g.clearUpdate();
        g.invalidate(doomed);
        CHECK(!g.isValid(doomed) && g.isValid(child) && g.isLive(doomed));
        const int w = g.value(other);
        const auto inner = g.clearUpdate();
        CHECK(!inner.updating);
        g.setUpdate(inner);
        g.flushInvalidations();
        g.updateSubgraph(root);
        CHECK(g.contains(inside.id) && g.value(inside) == 7);
        g.setUpdate(token);
        log.push_back("after");
        co_return v + w;
    });
    CHECK(g.value(r) == 2);
    CHECK((log == std::vector<std::string>{"other", "after"}));
    // What is read apart from the rule is not an input of it.
    CHECK(g.inputs(r.id) == std::vector<Id>{x.id});
    g.updateSubgraph(root);
    CHECK(log.back() == "gone" && !g.isLive(doomed) && !g.contains(inside.id));
    g.verify();
}

/// An update callback asked for in the middle runs before the next read from outside, and only then.
void callbacksWait() {
    Graph g;
    const auto x = g.input<int>(g.root(), 1);
    int called = 0;
    g.defaultContext().setUpdateCallback([&] { ++called; });
    const auto other = g.rule<int>(g.root(), [&](Context& c) -> RuleTask { co_return co_await c.read(x); });
    const auto r = g.rule<int>(g.root(), [&](Context& c) -> RuleTask {
        const int v = co_await c.read(x);
        const auto transactions = g.counter(CounterQueryType::transactions);
        g.withoutUpdate([&] {
            g.defaultContext().setNeedsUpdate();
            (void)g.value(other);
        });
        CHECK(called == 0 && g.counter(CounterQueryType::transactions) == transactions);
        co_return v;
    });
    CHECK(g.value(r) == 1 && called == 0 && g.needsUpdate());
    CHECK(g.value(r) == 1 && called == 1 && !g.needsUpdate());
}

/// The state of the rule outside is there again after what it reads, which may cancel both.
void cancellationReachesTheRuleOutside() {
    Graph g;
    const auto x = g.input<int>(g.root(), 1);
    std::vector<bool> cancelled;
    const auto inner = g.rule<int>(g.root(), [&](Context& c) -> RuleTask {
        const int v = co_await c.read(x);
        if (v == 2) g.cancelUpdate();
        co_return v;
    });
    const auto outer = g.rule<int>(g.root(), [&](Context& c) -> RuleTask {
        const int v = co_await c.read(x);
        const int w = g.withoutUpdate([&] { return g.value(inner); });
        cancelled.push_back(g.updateWasCancelled());
        if (v == 3) g.cancelUpdate();
        co_return v + w;
    });
    CHECK(g.value(outer) == 2 && !g.isDirty(outer.id));
    g.set(x, 2);
    CHECK(g.value(outer) == 4 && g.isDirty(outer.id) && g.isDirty(inner.id));
    // Cancelling the one outside does not touch what had ended.
    g.set(x, 3);
    CHECK(g.value(outer) == 6 && g.isDirty(outer.id) && !g.isDirty(inner.id));
    CHECK((cancelled == std::vector<bool>{false, true, false}));
}

/// An error in what is read, or a token that nobody gives back, leaves nothing behind.
void nothingIsLeftBehind() {
    Graph g;
    const auto doomed = g.makeSubgraph();
    const auto x = g.input<int>(g.root(), 1);
    const auto fails = g.rule<int>(g.root(), [&](Context& c) -> RuleTask {
        if (co_await c.read(x) == 1) throw std::runtime_error("no");
        co_return 5;
    });
    const auto r = g.rule<int>(g.root(), [&](Context& c) -> RuleTask {
        const int v = co_await c.read(x);
        rejects([&] { g.withoutUpdate([&] { return g.value(fails); }); });
        CHECK(g.isUpdating() && g.currentAttribute() && !g.updateWasCancelled());
        co_return v;
    });
    CHECK(g.value(r) == 1);
    const auto forgets = g.rule<int>(g.root(), [&](Context& c) -> RuleTask {
        const int v = co_await c.read(x);
        (void)g.clearUpdate();
        co_return v;
    });
    CHECK(g.value(forgets) == 1);
    CHECK(!g.isUpdating() && g.counter(CounterQueryType::threadUpdating) == 0);
    g.invalidate(doomed);
    CHECK(!g.isLive(doomed));
}

/// A context is being updated while one of its rules is, though another one reads meanwhile.
void contextsOfTheRulesUnderWay() {
    Graph g;
    auto shared = g.makeSharedContext();
    const auto theirs = shared->makeSubgraph(g.root());
    const auto x = g.input<int>(g.root(), 1);
    auto updating = [&] {
        return std::pair{g.counter(CounterQueryType::contextThreadUpdating),
                         shared->counter(CounterQueryType::contextThreadUpdating)};
    };
    using Pair = std::pair<std::uint64_t, std::uint64_t>;
    const auto mine = g.rule<int>(g.root(), [&](Context& c) -> RuleTask {
        CHECK((updating() == Pair{1, 1}));
        co_return co_await c.read(x);
    });
    const auto r = g.rule<int>(theirs, [&](Context& c) -> RuleTask {
        CHECK((updating() == Pair{0, 1}));
        const int v = g.withoutUpdate([&] {
            CHECK((updating() == Pair{0, 1}));
            return g.value(mine);
        });
        CHECK((updating() == Pair{0, 1}));
        co_return v + co_await c.read(x);
    });
    CHECK(g.value(r) == 2);
    CHECK((updating() == Pair{0, 0}));
}
} // namespace

int main() {
    teardownWaits();
    callbacksWait();
    cancellationReachesTheRuleOutside();
    nothingIsLeftBehind();
    contextsOfTheRulesUnderWay();
}
