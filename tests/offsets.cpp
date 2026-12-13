#include "rules/context.h"
#include "tests/check.h"
#include <cstddef>
struct Pair {
    std::uint32_t first, second;
    bool operator==(const Pair&) const = default;
};
// Adapted from IndirectTests, OffsetAttributeTests, OffsetReservationSizeTests,
// IndirectOutputEdgeReservationTests, and OffsetIndirectEdgeCompareTests.
int main() {
    atg::Graph g;
    auto srcOwner = g.makeSubgraph(), viewOwner = g.makeSubgraph(), readerOwner = g.makeSubgraph();
    auto source = g.input<Pair>(srcOwner, {10, 20});
    auto field = g.offset<Pair, std::uint32_t>(viewOwner, source, offsetof(Pair, second));
    CHECK(g.reservation(field.id).size == 16);
    CHECK(!g.valueReservation(field.id).size);
    CHECK(!g.outputBlock(source.id).size); // Offset creation reserves no source output room.
    CHECK(g.value(field) == 20);
    CHECK(!g.outputBlock(source.id).size); // Outside reads reserve no output room either.
    int runs = 0;
    auto reader = g.rule<std::uint32_t>(readerOwner, [&](atg::Context& c) -> atg::RuleTask {
        ++runs; co_return co_await c.read(field);
    });
    CHECK(g.value(reader) == 20 && runs == 1);
    CHECK(g.outputBlock(source.id).size == 8);
    CHECK(!g.outputBlock(field.id).size);
    auto probe = g.input<std::uint32_t>(srcOwner, 0);
    CHECK(g.reservation(probe.id).start == 68);
    g.set(source, Pair{30, 20});
    CHECK(g.value(reader) == 20 && runs == 1);
    g.set(source, Pair{30, 40});
    CHECK(g.value(reader) == 40 && runs == 2);
    auto alias = g.offset<std::uint32_t, std::uint32_t>(viewOwner, field, 0);
    CHECK(alias == field);
    auto mutableOwner = g.makeSubgraph();
    auto indirect = g.indirect<Pair>(mutableOwner, source);
    CHECK(!g.isDirty(indirect.id));
    CHECK(g.reservation(indirect.id).start == 24 && g.reservation(indirect.id).size == 40);
    CHECK(g.value(indirect) == Pair{30, 40});
    auto reader2 = g.rule<Pair>(readerOwner, [=](atg::Context& c) -> atg::RuleTask {
        co_return co_await c.read(indirect);
    });
    CHECK(g.value(reader2) == Pair{30, 40});
    CHECK(g.outputBlock(indirect.id).size == 8);
    auto next = g.input<std::uint32_t>(mutableOwner, 0);
    CHECK(g.reservation(next.id).start == 72);
    auto other = g.input<Pair>(srcOwner, {1, 2});
    g.setSource(indirect.id, other.id);
    CHECK(g.value(reader2) == Pair{1, 2});
    CHECK(g.source(indirect.id) == other.id);
    g.resetSource(indirect.id);
    CHECK(g.value(reader2) == Pair{30, 40});
    auto dependency = g.input<int>(srcOwner, 1);
    g.setDependency(indirect.id, dependency.id);
    CHECK(g.dependency(indirect.id) == dependency.id);
    CHECK(g.outputBlock(dependency.id).size == 8);
    rejects([&] { g.set(indirect, Pair{0, 0}); });
    rejects([&] { g.set(field, std::uint32_t(0)); });
    rejects([&] { g.setSource(indirect.id, indirect.id); });
    rejects([&] { g.offset<Pair, std::uint64_t>(viewOwner, source, 1); });
    auto chain = g.input<int>(srcOwner, 1);
    for (int i = 0; i < 10000; ++i) chain = g.indirect<int>(viewOwner, chain);
    CHECK(g.value(chain) == 1);
    g.setDependency(indirect.id, {});
    g.invalidate(viewOwner);
    CHECK(!g.contains(field.id));
    CHECK(g.outputBlock(source.id).size == 8); // Capacity never shrinks.
    auto directReader = g.rule<Pair>(readerOwner, [=](atg::Context& c) -> atg::RuleTask {
        co_return co_await c.read(source);
    });
    CHECK(g.value(directReader) == Pair{30, 40});
    {
        atg::Graph graph;
        auto input = graph.input<int>(graph.root(), 7);
        auto indirect = graph.indirect<int>(graph.root(), input);
        int runs = 0;
        auto reader = graph.rule<int>(graph.root(), [&](atg::Context& c) -> atg::RuleTask {
            ++runs;
            co_return co_await c.read(indirect);
        });
        CHECK(graph.value(reader) == 7);
        auto version = graph.version(indirect.id);
        auto state = graph.valueState(indirect.id);
        std::vector<atg::TraceEvent> events;
        graph.addTrace([&](const atg::TraceEvent& event) { events.push_back(event); });
        graph.setSource(indirect.id, input.id);
        CHECK(events.size() == 1);
        CHECK(events[0].kind == atg::TraceEventKind::setSource);
        CHECK(events[0].primary == indirect.id && events[0].secondary == input.id);
        CHECK(graph.version(indirect.id) == version);
        CHECK(graph.valueState(indirect.id) == state);
        CHECK(!graph.isDirty(reader.id));
        CHECK(graph.value(reader) == 7 && runs == 1);
    }

    {
        atg::Graph graph;
        auto first = graph.input<Pair>(graph.root(), {1, 7});
        auto second = graph.input<Pair>(graph.root(), {2, 7});
        auto indirect = graph.indirect<Pair>(graph.root(), first);
        auto field = graph.offset<Pair, std::uint32_t>(graph.root(), indirect, offsetof(Pair, second));
        int runs = 0;
        auto reader = graph.rule<std::uint32_t>(graph.root(), [&](atg::Context& c) -> atg::RuleTask {
            ++runs;
            auto value = co_await c.readChanged(field);
            CHECK(value.changed);
            co_return value.value;
        });
        CHECK(graph.value(reader) == 7 && runs == 1);
        graph.setSource(indirect.id, second.id);
        CHECK(graph.value(reader) == 7);
        CHECK(runs == 2);
        graph.setSource(indirect.id, second.id);
        CHECK(graph.value(reader) == 7 && runs == 2);
    }

}
