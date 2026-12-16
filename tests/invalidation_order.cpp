#include "rules/context.h"
#include "tests/check.h"
#include <vector>
// Native (Subgraph::invalidate_now) marks and traces each descendant when it discovers it, walking the child list
// in order, and Subgraph::remove_child moves the parent's last child into the freed slot.
// Found by the teardown-1..3 replays (child subgraphs of a removed ForEach traced in reverse).
namespace {
std::vector<atg::Id> invalidatedOrder(atg::Graph& g, atg::Id doomed) {
    std::vector<atg::Id> order;
    auto trace = g.addTrace([&](const atg::TraceEvent& e) {
        if (e.kind == atg::TraceEventKind::invalidateSubgraph) order.push_back(e.primary);
    });
    g.invalidate(doomed);
    g.removeTrace(trace);
    return order;
}
}
int main() {
    {   // Children in child-list order, grandchildren after their whole generation.
        atg::Graph g;
        auto parent = g.makeSubgraph(g.root());
        auto a = g.makeSubgraph(parent), b = g.makeSubgraph(parent), c = g.makeSubgraph(parent);
        auto a1 = g.makeSubgraph(a);
        CHECK(invalidatedOrder(g, parent) == std::vector<atg::Id>{parent, a, b, c, a1});   // red: parent, c, b, a, a1
    }
    {   // Invalidating a child refills its slot with the parent's last child.
        atg::Graph g;
        auto parent = g.makeSubgraph(g.root());
        auto a = g.makeSubgraph(parent), b = g.makeSubgraph(parent), c = g.makeSubgraph(parent), d = g.makeSubgraph(parent);
        g.invalidate(a);
        CHECK(invalidatedOrder(g, parent) == std::vector<atg::Id>{parent, d, b, c});   // red: parent, d, c, b
    }
    {   // Deferred while updating: the children are traced when the batch is flushed, still in child-list order.
        atg::Graph g;
        auto parent = g.makeSubgraph(g.root());
        auto a = g.makeSubgraph(parent), b = g.makeSubgraph(parent);
        auto trigger = g.input<int>(g.root(), 0);
        std::vector<atg::Id> order;
        g.addTrace([&](const atg::TraceEvent& e) {
            if (e.kind == atg::TraceEventKind::invalidateSubgraph) order.push_back(e.primary);
        });
        auto rule = g.rule<int>(g.root(), [&](atg::Context& ctx) -> atg::RuleTask {
            auto value = co_await ctx.read(trigger);
            if (value) {
                g.invalidate(parent);
                CHECK(order == std::vector<atg::Id>{parent});
            }
            co_return value;
        });
        CHECK(g.value(rule) == 0);
        g.set(trigger, 1);
        CHECK(g.value(rule) == 1);
        g.flushInvalidations();
        CHECK(order == std::vector<atg::Id>{parent, a, b});   // red: parent, b, a
    }
}
