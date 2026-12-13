#include "rules/context.h"
#include "tests/check.h"
// Adapted from InvalidateAllValuesTests, DeferredInvalidationDeliveryTests,
// SubgraphInvalidationInRuleTests, WriteDuringUpdateTests and SetValueReservationTests.
int main() {
    atg::Graph g;
    auto parent = g.makeSubgraph(g.root()), child = g.makeSubgraph(parent);
    auto p = g.input<int>(parent, 1), ch = g.input<int>(child, 2);
    std::vector<int> notices;
    g.onInvalidate(parent, [&] { notices.push_back(1); CHECK(g.contains(ch.id)); });
    g.onInvalidate(parent, [&] { notices.push_back(2); CHECK(g.contains(ch.id)); });
    g.onInvalidate(child, [&] { notices.push_back(3); CHECK(g.contains(p.id)); });
    auto tail = g.input<int>(parent, 0);
    CHECK(g.reservation(tail.id).start == 80); // One observer block, not one per observer.
    auto deferred = g.beginDeferringInvalidation();
    g.invalidate(parent);
    CHECK(!g.isValid(parent) && g.isValid(child));
    CHECK(g.children(g.root()).empty());
    g.endDeferringInvalidation(deferred);
    CHECK(notices == std::vector<int>({1, 2, 3}));
    int runs = 0;
    auto a = g.rule<int>(g.root(), [&](atg::Context&) -> atg::RuleTask { ++runs; co_return 42; });
    CHECK(g.value(a) == 42 && runs == 1);
    g.invalidateAllValues();
    CHECK(g.stored(a) == 42);
    CHECK(g.value(a) == 42 && runs == 2);
    auto initial = g.input<int>(g.root(), 10);
    auto ind = g.indirect(g.root(), initial);
    auto r = g.rule<int>(g.root(), [=](atg::Context& c) -> atg::RuleTask {
        co_return (co_await c.read(ind)) + 1;
    });
    CHECK(g.value(r) == 11);
    auto dead = g.makeSubgraph();
    auto redirected = g.input<int>(dead, 77);
    g.setSource(ind.id, redirected.id);
    CHECK(g.value(r) == 78);
    g.invalidate(dead);
    CHECK(g.source(ind.id) == initial.id && !g.isDirty(r.id));
    CHECK(g.value(r) == 78);
    g.set(initial, 100);
    CHECK(g.value(r) == 101);
    auto target = g.input<int>(g.root(), 0);
    auto writer = g.rule<int>(g.root(), [&](atg::Context&) -> atg::RuleTask {
        g.set(target, 5); co_return 1;
    });
    CHECK(g.value(writer) == 1 && g.value(target) == 5);
    auto targetReader = g.rule<int>(g.root(), [=](atg::Context& c) -> atg::RuleTask {
        co_return co_await c.read(target);
    });
    CHECK(g.value(targetReader) == 5);
    g.invalidateValue(writer.id);
    rejects([&] { g.value(writer); });
    struct Pair { int x, y; bool operator==(const Pair&) const = default; };
    auto sourceOwner = g.makeSubgraph(), offsetOwner = g.makeSubgraph();
    auto pair = g.input<Pair>(sourceOwner, {1, 2});
    auto offset = g.offset<Pair, int>(offsetOwner, pair, offsetof(Pair, y));
    auto throughOffset = g.rule<int>(g.root(), [=](atg::Context& c) -> atg::RuleTask {
        co_return co_await c.read(offset);
    });
    CHECK(g.value(throughOffset) == 2);
    g.invalidate(sourceOwner);
    CHECK(g.inputs(throughOffset.id).empty() && !g.isDirty(throughOffset.id));
    CHECK(g.value(throughOffset) == 2);
    atg::Zone zone;
    CHECK(zone.allocate(0, 1).start == 24);
    auto boxed = g.input<int>(g.root(), 0, {256, 8});
    CHECK(g.reservation(boxed.id).size == 40); // Bodies above 128 bytes reserve one pointer.
}
