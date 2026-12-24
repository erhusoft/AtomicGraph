// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  let_go.cpp
//
// Subgraphs that end because nobody holds them any more.
#include "rules/context.h"
#include "tests/check.h"
#include <memory>
#include <string>
#include <thread>
#include <vector>

using namespace atg;

namespace {
using Log = std::vector<std::string>;

struct Fixture {
    Graph g;
    Log log;

    Id make(const std::string& name, Id parent = {}) {
        const auto s = g.makeStandaloneSubgraph();
        if (parent) g.addChild(parent, s);
        g.onInvalidate(s, [this, name] { log.push_back(name); });
        return s;
    }
    Log told() { return std::exchange(log, {}); }
};

void theLastOne() {
    Fixture f;
    auto& g = f.g;
    const auto parent = f.make("parent"), child = f.make("child", parent), below = f.make("below", child);
    const auto first = g.hold(child), second = g.hold(child);
    CHECK(first && first == second);
    Graph::letGo(first);
    CHECK(g.isValid(child) && f.log.empty());
    // Its parent does not hold it, and it takes with it what is below.
    Graph::letGo(second);
    CHECK((f.told() == Log{"child", "below"}));
    CHECK(!g.isLive(child) && !g.isLive(below) && g.childCount(parent) == 0);
    // Nobody has ever held this one.
    CHECK(g.isValid(parent));
    rejects([&] { g.hold(child); });
}

void whileItWaits() {
    Fixture f;
    auto& g = f.g;
    const auto parent = f.make("parent"), child = f.make("child", parent), other = f.make("other", parent);
    const auto a = g.input<int>(child, 1);
    const auto held = g.hold(child), ended = g.hold(other);
    const auto was = g.beginDeferringInvalidation();
    Graph::letGo(held);
    CHECK(!g.isValid(child) && g.isLetGo(child) && !g.hold(child) && g.childCount(parent) == 1 && g.value(a) == 1);
    // One that is ending anyway can still be held.
    g.invalidate(other);
    const auto again = g.hold(other);
    CHECK(again == ended && !g.isLetGo(other));
    Graph::letGo(ended);
    Graph::letGo(again);
    CHECK(g.isLetGo(other) && f.log.empty());
    g.endDeferringInvalidation(was);
    CHECK((f.told() == Log{"other", "child"}));
}

void afterItEnded() {
    SubgraphHold* left = nullptr;
    {
        Fixture f;
        auto& g = f.g;
        const auto s = f.make("s"), t = f.make("t");
        const auto held = g.hold(s);
        left = g.hold(t);
        g.invalidate(s);
        CHECK((f.told() == Log{"s"}));
        // Another one takes its place, and has nothing to do with who held the one before.
        const auto next = f.make("next");
        CHECK(next.index() == s.index());
        std::thread([&] { Graph::letGo(held); }).join();
        CHECK(g.isValid(next) && f.log.empty());
    }
    Graph::letGo(left);
}

void theRoot() {
    Fixture f;
    const auto held = f.g.hold(f.g.root());
    Graph::letGo(held);
    CHECK(f.g.isValid(f.g.root()) && f.g.hold(f.g.root()));
    f.g.invalidate();
    CHECK(!f.g.isLive(f.g.root()));
}

/// A pass over `top`, where the first rule to run lets the other two go: one that nobody else holds waits for its turn.
void inAPass() {
    Fixture f;
    auto& g = f.g;
    const auto top = f.make("top"), last = f.make("last", top), next = f.make("next", top), first = f.make("first", top);
    std::vector<SubgraphHold*> held{g.hold(last), g.hold(next)};
    const auto add = [&](Id s, std::string name, std::function<void()> does = {}) {
        g.setFlags(g.rule<int>(s, [&f, name, does](Context&) -> RuleTask {
            f.log.push_back("run " + name);
            if (does) does();
            co_return 1;
        }).id, 1);
    };
    const auto below = f.make("below", next);
    add(below, "below");
    add(last, "last", [&] { CHECK(g.childCount(top) == 2); });
    add(next, "next");
    add(first, "first", [&] { Graph::letGo(held[1]); CHECK(!g.isLetGo(next)); });
    g.updateSubgraph(top, 1);
    // It has its turn, and what is below ends with it.
    CHECK((f.told() == Log{"run first", "run next", "next", "below", "run last"}));
    CHECK(!g.isLive(next) && g.isValid(last));
    Graph::letGo(held[0]);
    CHECK((f.told() == Log{"last"}));
}

/// The value that is written may be what held the subgraph of the attribute, which goes meanwhile. Its readers are told.
void byItsOwnValue() {
    struct Holds {
        std::shared_ptr<SubgraphHold> held;
        int n;
        bool operator==(const Holds& other) const { return n == other.n; }
    };
    Fixture f;
    auto& g = f.g;
    const auto s = f.make("s"), t = f.make("t");
    const auto a = g.input<Holds>(s, {{g.hold(s), Graph::letGo}, 1});
    const auto r = g.rule<int>(t, [&f, a](Context& c) -> RuleTask {
        const auto n = (co_await c.read(a)).n;
        f.log.push_back("run");
        co_return n;
    });
    CHECK(g.value(r) == 1);
    CHECK((f.told() == Log{"run"}));
    g.set(a, Holds{nullptr, 2});
    CHECK((f.told() == Log{"s"}) && !g.contains(a.id) && g.isDirty(r.id));
}
}

int main() {
    theLastOne();
    whileItWaits();
    afterItEnded();
    theRoot();
    inAPass();
    byItsOwnValue();
}
