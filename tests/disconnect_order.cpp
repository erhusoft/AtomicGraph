#include "rules/context.h"
#include "tests/check.h"
#include <cstddef>
#include <cstdint>
#include <utility>
#include <vector>
// Tests the order in which a removed subgraph disconnects its members from surviving readers.
namespace {
struct Pair {
    int x, y;
    bool operator==(const Pair&) const = default;
};
using Removal = std::pair<atg::Id, atg::Id>;
}

int main() {
    atg::Graph graph;
    const auto root = graph.root();
    const auto other = graph.makeSubgraph(root);
    const auto owner = graph.makeSubgraph(root);
    const auto source = graph.input<Pair>(other, {1, 2});

    // Fill page 0 up to byte 496: three 64-bit inputs take 40 bytes each and eleven int
    // inputs take 32. The next input opens page 1 and frees the last 16 bytes of page 0.
    std::vector<atg::Attribute<std::int64_t>> wide;
    std::vector<atg::Attribute<int>> narrow;
    for (int i = 0; i < 3; ++i) wide.push_back(graph.input<std::int64_t>(owner, i));
    for (int i = 0; i < 11; ++i) narrow.push_back(graph.input<int>(owner, i));
    const auto pageOne = graph.input<int>(owner, 0);
    // A 16-byte projection created afterwards reuses that block, so the newest member lives on page 0.
    const auto projection = graph.offset<Pair, int>(owner, source, offsetof(Pair, y));
    for (auto member : wide) CHECK(graph.reservation(member.id).local == 0);
    for (auto member : narrow) CHECK(graph.reservation(member.id).local == 0);
    CHECK(graph.reservation(pageOne.id).local == 1);
    CHECK(graph.reservation(projection.id).local == 0);

    // Within a page, flagged members come first, the most recently flagged first.
    graph.setFlags(narrow[1].id, 1);
    graph.setFlags(narrow[4].id, 1);

    // Each member has one reader in a surviving subgraph, so each disconnection traces one removal.
    std::vector<Removal> removals;
    auto read = [&](auto member) {
        auto reader = graph.rule<int>(root, [member](atg::Context& ctx) -> atg::RuleTask {
            co_return static_cast<int>(co_await ctx.read(member));
        });
        CHECK(graph.value(reader) >= 0);
        return Removal{reader.id, member.id};
    };
    std::vector<Removal> wideReads, narrowReads;
    for (auto member : wide) wideReads.push_back(read(member));
    for (auto member : narrow) narrowReads.push_back(read(member));
    const auto pageOneRead = read(pageOne);
    const auto projectionRead = read(projection);

    graph.addTrace([&](const atg::TraceEvent& event) {
        if (event.kind == atg::TraceEventKind::removeEdge) removals.emplace_back(event.primary, event.secondary);
    });
    graph.invalidate(owner);

    // Newer pages first. On page 0: flagged members, then the rest from the newest member back.
    std::vector<Removal> expected{pageOneRead, narrowReads[4], narrowReads[1], projectionRead};
    for (int i = 10; i >= 0; --i)
        if (i != 1 && i != 4) expected.push_back(narrowReads[static_cast<std::size_t>(i)]);
    for (int i = 2; i >= 0; --i) expected.push_back(wideReads[static_cast<std::size_t>(i)]);
    CHECK(removals == expected);
    graph.verify();
}
