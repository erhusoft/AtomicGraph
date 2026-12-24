// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  release_order.cpp
//
//  In which order values, observers and subgraphs are let go.

#include "rules/context.h"
#include "tests/check.h"
#include <memory>
#include <string>
#include <vector>

namespace {
using Log = std::vector<std::string>;

/// Something that says when it goes.
std::shared_ptr<int> held(Log& log, std::string name) {
    return {new int(0), [&log, name = std::move(name)](int* value) { log.push_back(name); delete value; }};
}

void values() {
    atg::Graph g;
    Log log;
    const auto s = g.makeSubgraph(g.root());
    std::vector<atg::Id> all;
    for (int i = 0; i < 4; ++i) all.push_back(g.input<std::shared_ptr<int>>(s, held(log, std::to_string(i))).id);
    // Those with flags go first, the last one that got them before. One that loses them is as if it was new.
    g.setFlags(all[1], 1);
    g.setFlags(all[0], 2);
    g.setFlags(all[2], 1);
    g.setFlags(all[1], 4);
    g.setFlags(all[2], 0);
    g.invalidate(s);
    CHECK((log == Log{"0", "1", "2", "3"}));
}

void severalPages() {
    atg::Graph g;
    std::vector<int> order;
    const auto s = g.makeSubgraph(g.root());
    for (int i = 0; i < 300; ++i)
        g.input<std::shared_ptr<int>>(s, std::shared_ptr<int>(new int(i), [&](int* n) { order.push_back(*n); delete n; }));
    g.invalidate(s);
    CHECK(order.size() == 300);
    for (int i = 0; i < 300; ++i) CHECK(order[static_cast<std::size_t>(i)] == 299 - i);
}

void observers() {
    atg::Graph g;
    Log log;
    const auto s = g.makeSubgraph(g.root());
    std::vector<atg::ObserverId> ids;
    for (int i = 0; i < 5; ++i) {
        auto name = std::to_string(i);
        ids.push_back(g.onInvalidate(s, [&log, name, own = held(log, "of " + name)] { log.push_back(name); }));
    }
    g.removeObserver(s, ids[1]);
    g.removeObserver(s, ids[1]);
    CHECK(log == Log{"of 1"});
    log.clear();
    g.removeObserver(s, ids[3]);
    CHECK(log == Log{"of 3"});
    log.clear();
    // The last one took the place of the second one, and what each one has goes after it is called.
    g.invalidate(s);
    CHECK((log == Log{"0", "of 0", "4", "of 4", "2", "of 2"}));
}

struct Three {
    atg::Graph g;
    Log log;
    std::vector<atg::Id> s;
    Three() {
        for (int i = 0; i < 3; ++i) {
            s.push_back(g.makeSubgraph(g.root()));
            g.input<std::shared_ptr<int>>(s.back(), held(log, "value " + std::to_string(i)));
        }
    }
    std::string valid() const {
        std::string said;
        for (auto each : s) said += g.isValid(each) ? '+' : '-';
        return said;
    }
};

void wholeGraph() {
    Three t;
    int gone = 0, edges = 0;
    t.g.addTrace([&](const atg::TraceEvent& e) {
        gone += e.kind == atg::TraceEventKind::invalidateSubgraph;
        edges += e.kind == atg::TraceEventKind::removeEdge;
    });
    // The last one reads from the first one, and keeps what it has.
    const auto a = t.g.input<int>(t.s[0], 7);
    const auto r = t.g.rule<int>(t.s[2], [&](atg::Context& ctx) -> atg::RuleTask { co_return co_await ctx.read(a) + 1; });
    CHECK(t.g.value(r) == 8);
    t.g.addChild(t.s[2], t.s[0]);
    for (int i = 0; i < 3; ++i) t.g.onInvalidate(t.s[static_cast<std::size_t>(i)], [&, i] {
        t.log.push_back(std::to_string(i) + " " + t.valid());
        if (i == 1) t.log.push_back(std::to_string(t.g.value(r)));
    });
    // One that waits goes in its turn all the same, and is not announced again.
    const bool was = t.g.beginDeferringInvalidation();
    CHECK(!was);
    t.g.invalidate(t.s[1]);
    CHECK(gone == 1 && t.log.empty());
    t.g.invalidate();
    CHECK((t.log == Log{"0 --+", "value 0", "1 --+", "8", "value 1", "2 ---", "value 2"}));
    CHECK(gone == 3 && edges == 0 && t.g.isInvalidated());
    t.g.invalidate();
    CHECK(gone == 3);
}

void oneEndsOthers() {
    {   // One that ends another takes it away at once.
        Three t;
        for (int i = 0; i < 3; ++i) t.g.onInvalidate(t.s[static_cast<std::size_t>(i)], [&, i] {
            t.log.push_back("told " + std::to_string(i));
            if (i == 0) { t.g.invalidate(t.s[2]); t.g.invalidate(); t.log.push_back("asked"); }
        });
        t.g.invalidate();
        CHECK((t.log == Log{"told 0", "told 2", "value 2", "asked", "value 0", "told 1", "value 1"}));
    }
    {   // One that ends its parent goes with it. All of them are told once.
        Three t;
        t.g.addChild(t.s[1], t.s[0]);
        for (int i = 0; i < 3; ++i) t.g.onInvalidate(t.s[static_cast<std::size_t>(i)], [&, i] {
            t.log.push_back("told " + std::to_string(i));
            if (i == 0) t.g.invalidate(t.s[1]);
        });
        t.g.invalidate();
        CHECK((t.log == Log{"told 0", "told 1", "value 1", "value 0", "told 2", "value 2"}));
    }
    {   // What is let go ends another one too.
        Three t;
        auto ends = std::shared_ptr<int>(new int(0), [&](int* value) { delete value; t.g.invalidate(t.s[2]); t.log.push_back("asked"); });
        t.g.input<std::shared_ptr<int>>(t.s[0], std::move(ends));
        t.g.addChild(t.s[2], t.s[0]);
        t.g.invalidate();
        CHECK((t.log == Log{"value 2", "asked", "value 0", "value 1"}));
    }
    {   // The whole graph ends while one of its subgraphs does.
        Three t;
        for (int i = 0; i < 3; ++i) t.g.onInvalidate(t.s[static_cast<std::size_t>(i)], [&, i] {
            t.log.push_back("told " + std::to_string(i));
            if (i == 1) t.g.invalidate();
        });
        t.g.invalidate(t.s[1]);
        CHECK(t.g.isInvalidated() && t.log.size() == 6 && t.log[0] == "told 1" && t.log[1] == "value 1");
    }
}
}

int main() {
    values();
    severalPages();
    observers();
    wholeGraph();
    oneEndsOthers();
}
