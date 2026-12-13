#include "rules/context.h"
#include "tests/check.h"
// Adapted from IdentityTests, SubgraphTests, NodeCacheAndUpdateCallbackTests,
// CacheRecyclingTests, CacheAndSidePageReservationTests, and EdgeVectorPageTests.
int main() {
    {
    atg::Graph g;
    auto layout = g.makeSubgraph();
    auto head = g.input<std::uint32_t>(layout, 1, {128, 8});
    auto head2 = g.input<std::uint32_t>(layout, 1, {120, 8});
    auto firstPage = g.reservation(head.id).page;
    auto cached = g.cached<std::uint32_t>(layout, 1, [&](atg::Id sg) {
        return g.input<std::uint32_t>(sg, 42);
    });
    CHECK(g.reservation(head2.id).page == firstPage);
    CHECK(g.reservation(cached.id).page == firstPage + 2);
    CHECK(g.reservation(cached.id).start == 64);
    auto cached2 = g.cached<std::uint32_t>(layout, 2, [&](atg::Id sg) {
        return g.input<std::uint32_t>(sg, 43);
    });
    CHECK(g.reservation(cached2.id).start == 96);
    auto cached3 = g.cached<std::uint64_t>(layout, 3, [&](atg::Id sg) {
        return g.input<std::uint64_t>(sg, 99);
    });
    CHECK(g.reservation(cached3.id).start == 168);
    g.invalidate(layout);
    CHECK(!g.contains(cached.id));
    }
    atg::Graph g;
    auto keep = g.input<int>(g.root(), 1);
    auto s = g.makeSubgraph(g.root());
    auto a = g.input<int>(s, 2);
    auto observerCount = 0;
    g.onInvalidate(s, [&] { ++observerCount; CHECK(g.contains(a.id)); });
    g.invalidate(s);
    CHECK(observerCount == 1 && !g.contains(a.id) && g.contains(keep.id));
    g.invalidate(s);
    CHECK(observerCount == 1);
    auto replacement = g.input<int>(g.root(), 3);
    CHECK(replacement.id.index() == a.id.index());
    CHECK(replacement.id != a.id && !g.contains(a.id));
    rejects([&] { g.invalidate(g.root()); });
    auto p = g.makeSubgraph(), q = g.makeSubgraph(p, 2), r = g.makeSubgraph(p);
    g.invalidate(p);
    CHECK(g.isLive(q) && !g.isLive(r));
    CHECK(g.children(q).empty());
    auto deferred = g.makeSubgraph();
    auto d = g.input<int>(deferred, 4);
    auto outer = g.beginDeferringInvalidation();
    CHECK(!outer && g.beginDeferringInvalidation());
    g.invalidate(deferred);
    CHECK(!g.isValid(deferred) && g.contains(d.id));
    rejects([&] { g.input<int>(deferred, 0); });
    g.endDeferringInvalidation(true);
    CHECK(g.contains(d.id));
    g.endDeferringInvalidation(outer);
    CHECK(!g.contains(d.id));
    auto owner = g.makeSubgraph();
    auto source = g.input<int>(g.root(), 10);
    int creations = 0;
    auto create = [&](atg::Id sg) {
        ++creations;
        return g.rule<int>(sg, [=](atg::Context& c) -> atg::RuleTask {
            co_return (co_await c.read(source)) + 1;
        });
    };
    auto c1 = g.cached<int>(owner, std::string("k"), create);
    CHECK(g.cached<int>(owner, std::string("k"), create) == c1);
    CHECK(creations == 1 && g.value(c1) == 11);
    g.collectCache(3);
    CHECK(g.contains(c1.id));
    auto c2 = g.cached<int>(owner, std::string("new"), create);
    CHECK(c2 == c1 && creations == 2); // Age 2 permits oldest-node takeover.
    CHECK(!g.cachedIfExists<int>(owner, std::string("k")));
    CHECK(g.value(c2) == 11);
    g.collectCache(2);
    CHECK(!g.contains(c2.id) && g.outputs(source.id).empty());
    auto parkedInput = g.cached<int>(owner, 100, [&](atg::Id sg) { return g.input<int>(sg, 5); });
    g.setFlags(parkedInput.id, 4);
    g.collectCache(3);
    auto reusedInput = g.cached<int>(owner, 101, [&](atg::Id sg) { return g.input<int>(sg, 99); });
    CHECK(reusedInput == parkedInput && g.value(reusedInput) == 5);
    CHECK(g.flags(reusedInput.id) == 4);
    auto passOwner = g.makeSubgraph();
    auto agedByInvalidation = g.cached<int>(passOwner, 1, [&](atg::Id sg) { return g.input<int>(sg, 8); });
    g.invalidate(g.makeSubgraph());
    auto afterPass = g.cached<int>(passOwner, 2, [&](atg::Id sg) { return g.input<int>(sg, 9); });
    CHECK(afterPass == agedByInvalidation);
    auto edgeOwner = g.makeSubgraph();
    auto dying = g.makeSubgraph();
    auto dep = g.input<int>(dying, 7);
    auto reader = g.rule<int>(edgeOwner, [=](atg::Context& c) -> atg::RuleTask {
        co_return co_await c.read(dep);
    });
    CHECK(g.value(reader) == 7);
    g.invalidate(dying);
    CHECK(g.inputs(reader.id).empty() && !g.isDirty(reader.id));
    CHECK(g.value(reader) == 7);
    g.invalidateValue(reader.id);
    rejects([&] { g.value(reader); });
    auto during = g.makeSubgraph();
    auto live = g.input<int>(during, 5);
    auto inv = g.rule<int>(g.root(), [&](atg::Context& c) -> atg::RuleTask {
        g.invalidate(during); co_return co_await c.read(live);
    });
    CHECK(g.value(inv) == 5 && g.contains(live.id));
    g.flushInvalidations();
    CHECK(!g.contains(live.id));
    {
        atg::Graph graph;
        auto child = graph.makeSubgraph();
        auto value = graph.input<int>(child, 7);
        int hooks = 0;
        bool inside = false;
        graph.addTrace([&](const atg::TraceEvent& event) {
            if (event.kind == atg::TraceEventKind::invalidateSubgraph && event.primary == child) {
                CHECK(inside);
                CHECK(graph.contains(value.id));
                ++hooks;
            }
        });
        auto rule = graph.rule<int>(graph.root(), [&](atg::Context& c) -> atg::RuleTask {
            inside = true;
            graph.invalidate(child);
            CHECK(hooks == 1);
            inside = false;
            co_return co_await c.read(value);
        });
        CHECK(graph.value(rule) == 7);
        CHECK(graph.contains(value.id));
        graph.flushInvalidations();
        CHECK(!graph.contains(value.id));
        CHECK(hooks == 1);
    }

    {
        atg::Graph graph;
        auto parent = graph.makeSubgraph();
        auto child = graph.makeSubgraph(parent);
        auto input = graph.input<int>(child, 5);
        auto inside = graph.rule<int>(parent, [input](atg::Context& c) -> atg::RuleTask {
            co_return co_await c.read(input);
        });
        auto outside = graph.rule<int>(graph.root(), [input](atg::Context& c) -> atg::RuleTask {
            co_return co_await c.read(input);
        });
        CHECK(graph.value(inside) == 5);
        CHECK(graph.value(outside) == 5);
        std::vector<atg::Id> removed;
        graph.addTrace([&](const atg::TraceEvent& event) {
            if (event.kind == atg::TraceEventKind::removeEdge) removed.push_back(event.primary);
        });
        graph.invalidate(parent);
        CHECK(removed == std::vector<atg::Id>{outside.id});
        CHECK(graph.value(outside) == 5);
        CHECK(graph.inputs(outside.id).empty());
        graph.verify();
    }

}
