// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  many_graphs.cpp
//
// A program can create any number of graphs, one after another, and the identities of the old ones stay dead.
#include "rules/context.h"
#include "tests/check.h"
#include <memory>
#include <set>
#include <thread>
#include <vector>

using namespace atg;

namespace {
constexpr int all = 65535;

struct Old { Id attribute, subgraph; };

/// Uses a graph a bit. It must not know anything of the old ones.
Old use(const std::vector<Old>& old, int churn = 0) {
    Graph g;
    auto s = g.makeSubgraph(g.root());
    auto a = g.input<int>(s, 1);
    // The same places again and again, so that the last generation goes up.
    for (int i = 0; i < churn; ++i) { g.invalidate(s); s = g.makeSubgraph(g.root()); a = g.input<int>(s, 1); }
    const auto r = g.rule<int>(s, [a](Context& c) -> RuleTask { co_return co_await c.read(a) + 1; });
    CHECK(g.value(r) == 2);
    g.set(a, 2);
    CHECK(g.value(r) == 3);
    for (const auto& each : old) CHECK(!g.contains(each.attribute) && !g.isLive(each.subgraph) && !g.hasEnded(each.subgraph));
    CHECK(g.contains(a.id) && g.isLive(s));
    return {r.id, s};
}

void oneAfterAnother() {
    std::vector<Old> old;
    for (int i = 0; i < 3; ++i) old.push_back(use({}, i * 5));
    // More than there are tags, and enough of them for each tag to be used again.
    for (int i = 0; i < 2 * all; ++i) { const auto made = use(old); if (i % 40000 == 0) old.push_back(made); }
    // The first tags have been used three times by now, and no identity has been given twice.
    std::set<std::uint64_t> seen;
    for (const auto& each : old) CHECK(seen.insert(each.attribute.raw()).second);
}

void atTheSameTime() {
    std::vector<std::unique_ptr<Graph>> alive;
    for (int i = 0; i < all; ++i) alive.push_back(std::make_unique<Graph>());
    rejects([] { Graph another; });
    // The place of any of them is as good.
    alive[1000] = nullptr;
    const auto id = use({}).attribute;
    alive[1000] = std::make_unique<Graph>();
    CHECK(alive[1000]->root().graph() == id.graph() && !alive[1000]->contains(id));
    std::set<std::uint16_t> tags;
    for (const auto& each : alive) CHECK(tags.insert(each->root().graph()).second);
}

void inSomeThreads() {
    std::vector<std::thread> threads;
    for (int t = 0; t < 4; ++t) threads.emplace_back([] { for (int i = 0; i < 2000; ++i) use({}); });
    for (auto& each : threads) each.join();
}

/// A graph that has used the last generation keeps its tag for good.
void aTagIsUsedUp() {
    std::uint16_t tag = 0;
    {
        Graph g;
        tag = g.root().graph();
        // It is the same place each time, until it has no generations left.
        const auto first = g.makeSubgraph(g.root());
        auto last = first;
        while (last.generation() != UINT16_MAX) {
            g.invalidate(last);
            last = g.makeSubgraph(g.root());
            CHECK(last.index() == first.index());
        }
        g.invalidate(last);
        const auto next = g.makeSubgraph(g.root());
        CHECK(next.index() != first.index() && next.generation() == g.root().generation());
    }
    for (int i = 0; i < all; ++i) { Graph g; CHECK(g.root().graph() != tag); }
}
}

int main() {
    oneAfterAnother();
    atTheSameTime();
    inSomeThreads();
    aTagIsUsedUp();
}
