#include "rules/context.h"
#include "tests/check.h"
#include <cstddef>
#include <utility>
#include <vector>
// Tests the propagation slots that a producer keeps for its readers and for readers of its projections.
namespace {
struct Pair {
    int x, y;
    bool operator==(const Pair&) const = default;
};
using Removal = std::pair<atg::Id, atg::Id>;
void traceRemovals(atg::Graph& graph, std::vector<Removal>& removed) {
    graph.addTrace([&](const atg::TraceEvent& event) {
        if (event.kind == atg::TraceEventKind::removeEdge) removed.emplace_back(event.primary, event.secondary);
    });
}
}

int main() {
    // Releasing a reader's later slot moves the last slot into that reader's first slot.
    {
        atg::Graph graph;
        const auto root = graph.root();
        auto source = graph.input<Pair>(root, {1, 2});
        auto left = graph.offset<Pair, int>(root, source, offsetof(Pair, x));
        auto right = graph.offset<Pair, int>(root, source, offsetof(Pair, y));
        auto gate = graph.input<bool>(root, false);
        auto reader = graph.rule<int>(root, [=](atg::Context& ctx) -> atg::RuleTask {
            auto value = co_await ctx.read(left);
            if (co_await ctx.read(gate)) value += co_await ctx.read(right);
            co_return value;
        });
        auto direct = [&] {
            return graph.rule<int>(root, [=](atg::Context& ctx) -> atg::RuleTask {
                co_return (co_await ctx.read(source)).x;
            });
        };
        CHECK(graph.value(reader) == 1);
        auto middle = direct();
        CHECK(graph.value(middle) == 1);
        graph.set(gate, true);
        CHECK(graph.value(reader) == 3);
        auto last = direct();
        CHECK(graph.value(last) == 1);
        // Slots: reader(left), middle, reader(right), last.
        graph.set(gate, false);
        CHECK(graph.value(reader) == 1);
        graph.verify();
        // Slots: last, middle, reader(left). Propagation visits them in reverse.
        std::vector<atg::Id> dirtied;
        graph.addTrace([&](const atg::TraceEvent& event) {
            if (event.kind == atg::TraceEventKind::markDirty && event.changed) dirtied.push_back(event.primary);
        });
        graph.set(source, {5, 6});
        CHECK((dirtied == std::vector<atg::Id>{reader.id, middle.id, last.id}));
    }
    // A removed projection releases its reader's slot on a producer that survives.
    {
        atg::Graph graph;
        const auto root = graph.root();
        auto source = graph.input<Pair>(root, {1, 2});
        auto owner = graph.makeSubgraph(root);
        auto projection = graph.offset<Pair, int>(owner, source, offsetof(Pair, y));
        auto reader = graph.rule<int>(owner, [=](atg::Context& ctx) -> atg::RuleTask {
            co_return co_await ctx.read(projection);
        });
        CHECK(graph.value(reader) == 2);
        graph.invalidate(owner);
        graph.verify();
        graph.set(source, {3, 4});
        graph.verify();
    }
    // A producer removes edges in slot order, including edges through a projection in another removed subgraph.
    for (bool producerInParent : {true, false}) {
        atg::Graph graph;
        const auto root = graph.root();
        auto parent = graph.makeSubgraph(root);
        auto child = graph.makeSubgraph(parent);
        auto source = graph.input<Pair>(producerInParent ? parent : child, {1, 2});
        auto projection = graph.offset<Pair, int>(producerInParent ? child : parent, source, offsetof(Pair, y));
        auto direct = graph.rule<int>(root, [=](atg::Context& ctx) -> atg::RuleTask {
            co_return (co_await ctx.read(source)).x;
        });
        auto projected = graph.rule<int>(root, [=](atg::Context& ctx) -> atg::RuleTask {
            co_return co_await ctx.read(projection);
        });
        CHECK(graph.value(direct) == 1);
        CHECK(graph.value(projected) == 2);
        std::vector<Removal> removed;
        traceRemovals(graph, removed);
        graph.invalidate(parent);
        CHECK((removed == std::vector<Removal>{{direct.id, source.id}, {projected.id, projection.id}}));
        graph.verify();
    }
}
