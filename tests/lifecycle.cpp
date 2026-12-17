#include "rules/context.h"
#include "tests/check.h"
// Tests invalidation delivery, cached values, and writes during updates.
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
    // A queued owner can still receive dependency cleanup until its removal
    // batch starts. Reversing the queue reverses which cross-owner event survives.
    for (int scenario = 0; scenario < 4; ++scenario) {
        bool sourceFirst = (scenario & 1) != 0;
        atg::Graph graph;
        auto context = graph.makeSharedContext();
        auto readerOwner = context->makeSubgraph();
        auto sourceOwner = context->makeSubgraph();
        auto initial = graph.input<int>(readerOwner, 0);
        auto source = graph.input<int>(sourceOwner, 1);
        auto indirect = graph.indirect(readerOwner, initial);
        graph.setSource(indirect.id, source.id);
        auto consumer = graph.rule<int>(sourceOwner, [initial](atg::Context& c) -> atg::RuleTask {
            co_return co_await c.read(initial);
        });
        CHECK(graph.value(consumer) == 0);
        int clearedSources = 0, removedInputs = 0;
        graph.addTrace([&](const atg::TraceEvent& event) {
            if (event.kind == atg::TraceEventKind::setSource && event.primary == indirect.id)
                ++clearedSources;
            if (event.kind == atg::TraceEventKind::removeEdge && event.primary == consumer.id)
                ++removedInputs;
        });
        if ((scenario & 2) != 0) {
            graph.setSubgraphInvalidationOrderKey(sourceOwner, sourceFirst ? 10 : 20);
            graph.setSubgraphInvalidationOrderKey(readerOwner, sourceFirst ? 20 : 10);
            context->invalidate();
        } else {
            bool previous = graph.beginDeferringInvalidation();
            graph.invalidate(sourceFirst ? sourceOwner : readerOwner);
            graph.invalidate(sourceFirst ? readerOwner : sourceOwner);
            graph.endDeferringInvalidation(previous);
        }
        CHECK(clearedSources == (sourceFirst ? 0 : 1));
        CHECK(removedInputs == (sourceFirst ? 1 : 0));
        CHECK(!graph.contains(indirect.id) && !graph.contains(consumer.id));
    }
    {
        atg::Graph graph;
        auto owner = graph.makeSubgraph();
        auto input = graph.input<Pair>(owner, {1, 2});
        auto view = graph.offset<Pair, int>(graph.root(), input, offsetof(Pair, y));
        auto reader = graph.rule<int>(owner, [view](atg::Context& c) -> atg::RuleTask {
            co_return co_await c.read(view);
        });
        CHECK(graph.value(reader) == 2);
        int removedEdges = 0;
        graph.addTrace([&](const atg::TraceEvent& event) {
            if (event.kind == atg::TraceEventKind::removeEdge && event.primary == reader.id)
                ++removedEdges;
        });
        graph.invalidate(owner);
        CHECK(removedEdges == 0);
        CHECK(!graph.contains(reader.id));
    }
    {
        atg::Graph graph;
        auto producer = graph.input<Pair>(graph.root(), {1, 2});
        auto owner = graph.makeSubgraph();
        auto first = graph.offset<Pair, Pair>(owner, producer, 0);
        auto second = graph.offset<Pair, int>(owner, first, offsetof(Pair, y));
        auto indirect = graph.indirect(graph.root(), second);
        int redirects = 0;
        graph.addTrace([&](const atg::TraceEvent& event) {
            if (event.kind == atg::TraceEventKind::setSource && event.primary == indirect.id)
                ++redirects;
        });
        graph.invalidate(owner);
        CHECK(redirects == 0);
        CHECK(graph.contains(producer.id) && graph.contains(indirect.id));
    }
    for (bool viewSurvives : {false, true}) {
        atg::Graph graph;
        auto owner = graph.makeSubgraph();
        auto source = graph.input<Pair>(owner, {10, 20});
        auto root = graph.root();
        auto projectionOwner = viewSurvives ? root : owner;
        auto left = graph.offset<Pair, int>(projectionOwner, source, offsetof(Pair, x));
        auto right = graph.offset<Pair, int>(projectionOwner, source, offsetof(Pair, y));
        auto first = graph.rule<int>(root, [left, right](atg::Context& ctx) -> atg::RuleTask {
            auto y = co_await ctx.read(right);
            co_return y + (co_await ctx.read(left));
        });
        auto second = graph.rule<int>(root, [source](atg::Context& ctx) -> atg::RuleTask {
            co_return (co_await ctx.read(source)).x;
        });
        auto third = graph.rule<int>(root, [right](atg::Context& ctx) -> atg::RuleTask {
            co_return co_await ctx.read(right);
        });
        CHECK(graph.value(first) == 30);
        CHECK(graph.value(second) == 10);
        CHECK(graph.value(third) == 20);
        std::vector<std::pair<atg::Id, atg::Id>> removed;
        graph.addTrace([&](const atg::TraceEvent& event) {
            if (event.kind == atg::TraceEventKind::removeEdge) removed.emplace_back(event.primary, event.secondary);
        });
        graph.invalidate(owner);
        const std::vector<std::pair<atg::Id, atg::Id>> expected{
            {first.id, left.id}, {first.id, right.id}, {second.id, source.id}, {third.id, right.id},
        };
        CHECK(removed == expected);
        graph.verify();
    }
    atg::Zone zone;
    CHECK(zone.allocate(0, 1).start == 24);
    auto boxed = g.input<int>(g.root(), 0, {256, 8});
    CHECK(g.reservation(boxed.id).size == 40); // Bodies above 128 bytes reserve one pointer.
}
