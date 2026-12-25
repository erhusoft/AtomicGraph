#include "rules/context.h"
#include "tests/check.h"
// Exercises reservation sizing and edge-vector growth.
void edgeGrowth(bool separate) {
    atg::Graph g;
    auto readerOwner = g.makeSubgraph(), sourceOwner = separate ? g.makeSubgraph() : readerOwner;
    g.onInvalidate(readerOwner, [] {});
    if (separate) g.onInvalidate(sourceOwner, [] {});
    std::vector<atg::Attribute<std::int64_t>> inputs;
    for (int i = 0; i < 3; ++i) inputs.push_back(g.input<std::int64_t>(sourceOwner, i));
    auto r = g.rule<std::int64_t>(readerOwner, [=](atg::Context& c) -> atg::RuleTask {
        std::int64_t sum = 0;
        for (auto a : inputs) sum += co_await c.read(a);
        co_return sum;
    }, {8, 8});
    CHECK(g.value(r) == 3);
    CHECK(g.reservation(inputs[0].id).start == 48);
    CHECK(g.reservation(inputs[1].id).start == 88);
    CHECK(g.reservation(inputs[2].id).start == 128);
    auto nextReader = g.input<std::int64_t>(readerOwner, 9);
    CHECK(g.reservation(nextReader.id).start == (separate ? 120u : 272u));
    if (separate) {
        auto nextSource = g.input<std::int64_t>(sourceOwner, 9);
        CHECK(g.reservation(nextSource.id).start == 192);
    }
}
// A graph has a node for each attribute, and a view a subgraph for each of its parts: what few use is kept apart.
#if defined(_LIBCPP_VERSION) && UINTPTR_MAX == UINT64_MAX
static_assert(sizeof(atg::Block) == 16);
static_assert(sizeof(atg::Node) <= 304 + 2 * sizeof(std::function<void()>));
static_assert(sizeof(atg::Subgraph) <= 288);
#endif
int main() {
    edgeGrowth(false); edgeGrowth(true);
    atg::Graph g;
    auto a = g.input<std::string>(g.root(), "text", {}, {16, 8});
    CHECK(g.valueReservation(a.id).size == 16);
    auto r = g.rule<int>(g.root(), [](atg::Context&) -> atg::RuleTask { co_return 7; },
                         {12, 4}, {4, 4});
    CHECK(g.reservation(r.id).size == 40);
    CHECK(g.value(r) == 7 && g.valueReservation(r.id).size == 4);
}
