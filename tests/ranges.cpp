#include "rules/context.h"
#include "tests/check.h"
struct Pair { std::int64_t a, b; bool operator==(const Pair&) const = default; };
// Adapted from OffsetIndirectEdgeCompareTests (partial, full, zero and sticky ranges).
int main() {
    atg::Graph g;
    auto s = g.input<Pair>(g.root(), {1, 10});
    auto slice = g.slice(g.root(), s, offsetof(Pair, b), sizeof(std::int64_t));
    int runs = 0;
    auto r = g.rule<std::int64_t>(g.root(), [&](atg::Context& c) -> atg::RuleTask {
        ++runs; co_return (co_await c.read(slice)).b;
    });
    CHECK(g.value(r) == 10 && runs == 1);
    g.set(s, Pair{2, 10});
    CHECK(g.value(r) == 10 && runs == 1);
    CHECK(g.value(slice).a == 2); // A slice reads the full current value.
    g.set(s, Pair{2, 20}); g.set(s, Pair{2, 10});
    CHECK(g.value(r) == 10 && runs == 2); // A -> B -> A remains changed.
    auto zero = g.slice(g.root(), s, 0, 0);
    auto zeroOverSlice = g.slice(g.root(), slice, 0, 0);
    CHECK(g.reservation(zeroOverSlice.id).size == 16);
    int zeroRuns = 0;
    auto z = g.rule<Pair>(g.root(), [&](atg::Context& c) -> atg::RuleTask {
        ++zeroRuns; co_return co_await c.read(zero);
    });
    CHECK(g.value(z) == Pair{2, 10});
    g.set(s, Pair{9, 99});
    CHECK(g.value(z) == Pair{2, 10} && zeroRuns == 1);
    CHECK(g.value(zero) == Pair{9, 99});
    auto ind = g.indirect(g.root(), slice);
    int indirectRuns = 0;
    auto consumer = g.rule<Pair>(g.root(), [&](atg::Context& c) -> atg::RuleTask {
        ++indirectRuns; co_return co_await c.read(ind);
    });
    CHECK(g.value(consumer) == Pair{9, 99});
    g.set(s, Pair{10, 99});
    CHECK(g.value(consumer) == Pair{9, 99} && indirectRuns == 1);
    g.set(s, Pair{10, 100});
    CHECK(g.value(consumer) == Pair{10, 100} && indirectRuns == 2);
}
