// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  subgraph_loops.cpp
//
// Subgraphs that have each other, and the ties of those that are ending or have ended.
#include "rules/context.h"
#include "tests/check.h"
#include <string>
#include <vector>

using namespace atg;

namespace {
struct Fixture {
    Graph g;
    std::vector<std::string> log;
    Attribute<int> a = g.input<int>(g.root(), 1);

    /// A subgraph with a rule to update, which says when it runs and when it goes.
    Id make(const std::string& name) {
        const auto s = g.makeStandaloneSubgraph();
        const auto r = g.rule<int>(s, [this, name, from = a](Context& c) -> RuleTask {
            const int v = co_await c.read(from);
            log.push_back(name);
            co_return v;
        });
        g.setFlags(r.id, 1);
        g.onInvalidate(s, [this, name] { log.push_back(name + " gone"); });
        return s;
    }
    void said(std::vector<std::string> expected) { CHECK(log == expected); log.clear(); g.verify(); }
};

void eachOther() {
    Fixture f;
    auto& g = f.g;
    const auto p = f.make("p"), c = f.make("c"), alone = f.make("alone");
    g.addChild(p, c);
    g.addChild(c, p);
    CHECK(g.isAncestor(p, c) && g.isAncestor(c, p));
    CHECK(!g.isAncestor(alone, p) && !g.isAncestor(p, alone));
    CHECK(g.parentCount(p) == 1 && g.childCount(p) == 1);
    CHECK(g.isDirtySubgraph(p, 1) && g.isDirtySubgraph(c, 1) && !g.isDirtySubgraph(p, 2));
    g.updateSubgraph(p, 1);
    f.said({"p", "c"});
    g.set(f.a, 2);
    CHECK(g.isDirtySubgraph(p, 1) && g.isDirtySubgraph(c, 1));
    g.updateSubgraph(c, 1);
    f.said({"c", "p"});
    CHECK(!g.isDirtySubgraph(p, 1) && !g.isDirtySubgraph(c, 1));
    int visited = 0;
    g.forEach(p, 1, [&](Id) { ++visited; });
    CHECK(visited == 2);
    // Flags that come later go all the way around.
    const auto late = g.rule<int>(c, [](Context&) -> RuleTask { co_return 1; });
    g.setFlags(late.id, 4);
    CHECK(g.intersects(p, 4) && g.isDirtySubgraph(p, 4));
    rejects([&] { g.addChild(p, c); });
    g.invalidate(p);
    CHECK(!g.contains(late.id));
    f.said({"p gone", "c gone"});
}

void itself() {
    Fixture f;
    auto& g = f.g;
    const auto s = f.make("s"), t = f.make("t");
    for (auto each : {s, t}) g.addChild(each, each);
    CHECK(g.childCount(s) == 1 && g.parentCount(s) == 1);
    CHECK(!g.isAncestor(t, s));
    g.updateSubgraph(s, 1);
    f.said({"s"});
    g.removeChild(s, s);
    CHECK(g.childCount(s) == 0 && g.parentCount(s) == 0);
    g.addChild(s, t);
    g.invalidate(s);
    f.said({"s gone", "t gone"});
}

void underTheRoot() {
    Fixture f;
    auto& g = f.g;
    const auto x = f.make("x"), y = f.make("y"), z = f.make("z");
    g.addChild(x, y);
    g.addChild(y, z);
    g.addChild(z, x);
    g.addChild(g.root(), x);
    for (auto each : {x, g.root()}) rejects([&] { g.addChild(each, g.root()); });
    g.updateSubgraph(g.root(), 1);
    f.said({"x", "y", "z"});
    g.removeChild(z, x);
    CHECK(!g.isAncestor(y, x) && g.isAncestor(x, z));
    g.addChild(z, x);
    g.invalidate();
    CHECK((f.log == std::vector<std::string>{"z gone", "y gone", "x gone"}));
}

void ended() {
    Fixture f;
    auto& g = f.g;
    const auto s = f.make("s"), t = f.make("t");
    g.addChild(t, s);
    g.invalidate(s);
    CHECK(g.parentCount(s) == 0);
    g.addChild(t, s);
    CHECK(g.childCount(t) == 0);
    rejects([&] { g.addChild(s, t); });
    rejects([&] { (void)g.childCount(s); });
    Graph foreign;
    rejects([&] { g.addChild(t, foreign.makeSubgraph()); });
    rejects([&] { g.addChild(t, Id{}); });
    rejects([&] { (void)g.parentCount(Id{}); });
    f.said({"s gone"});
}

void ending() {
    Fixture f;
    auto& g = f.g;
    const auto s = f.make("s"), above = f.make("above"), below = f.make("below"), kept = f.make("kept");
    auto was = g.beginDeferringInvalidation();
    g.invalidate(s);
    // What is tied to it now goes with it.
    g.addChild(above, s);
    g.addChild(s, below);
    g.addChild(s, kept);
    g.removeChild(s, kept);
    CHECK(g.parentCount(s) == 1 && g.childCount(s) == 1 && !g.isValid(s) && g.isValid(below));
    CHECK(g.isDirtySubgraph(above, 1));
    g.updateSubgraph(above, 1);
    f.said({"above"});
    g.endDeferringInvalidation(was);
    CHECK(g.childCount(above) == 0 && g.isValid(above) && g.isValid(kept));
    f.said({"s gone", "below gone"});
    // Two that end, one under the other.
    const auto t = f.make("t");
    was = g.beginDeferringInvalidation();
    g.invalidate(t);
    g.addChild(above, t);
    g.invalidate(above);
    g.endDeferringInvalidation(was);
    f.said({"above gone", "t gone"});
    CHECK(g.isValid(kept));
}
}

int main() {
    eachOther();
    itself();
    underTheRoot();
    ended();
    ending();
}
