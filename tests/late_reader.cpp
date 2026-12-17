#include "rules/context.h"
#include "tests/check.h"

int main() {
    atg::Graph graph;
    const auto root = graph.root();
    const auto input = graph.input<int>(root, 0);
    const auto producer = graph.rule<int>(root, [input](atg::Context& ctx) -> atg::RuleTask {
        co_return co_await ctx.read(input);
    });
    const auto reader = graph.rule<int>(root, [&graph, producer](atg::Context&) -> atg::RuleTask {
        co_return graph.stored(producer);
    });
    CHECK(graph.value(producer) == 0);
    CHECK(graph.value(reader) == 0);

    graph.invalidateValue(producer.id);
    CHECK(graph.isDirty(producer.id));
    graph.addInput(reader.id, producer.id, true);
    CHECK(!graph.isDirty(reader.id));

    graph.set(input, 1);
    const bool readerWasDirtied = graph.isDirty(reader.id);
    CHECK(graph.value(reader) == 1);
    CHECK(readerWasDirtied);
    graph.verify();
}
