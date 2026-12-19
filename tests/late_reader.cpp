#include "rules/context.h"
#include "tests/check.h"

// A reader attached late, with an always-enabled edge, behind an ALREADY-DIRTY
// producer. Native (AttributeGraph 15.8.3, verified with LateReaderProbe against
// the real framework, 3/3 stable): the dirty walk stops at the already-dirty
// producer, so the late reader is NOT marked and a read of it returns the stale
// cached value. The reader re-validates when it is re-read after the producer's
// own update. Compute's propagate_dirty mirrors this: only newly dirtied nodes,
// main-thread transitions, and mutable indirects continue the walk.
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
    CHECK(!readerWasDirtied);        // The walk stops at the already-dirty producer.
    CHECK(graph.value(reader) == 0); // Stale cached value (native behavior).

    // A forced re-read of the late reader re-validates through the producer.
    graph.invalidateValue(reader.id);
    CHECK(graph.value(reader) == 1);
    graph.verify();
}
