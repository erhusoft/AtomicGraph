// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  given_values.cpp
//
// Rules that give their value before they end, once or more: each one counts when it is given.
#include "rules/context.h"
#include "tests/check.h"
#include <cstddef>
#include <memory>
#include <string>
#include <vector>

using namespace atg;

namespace {
struct Pair {
    int x, y;
    bool operator==(const Pair&) const = default;
};
/// Counts how many times it is compared, and whether it is still there.
struct Held {
    int n;
    std::shared_ptr<int> life;
    inline static int comparisons = 0;
    bool operator==(const Held& other) const { ++comparisons; return n == other.n; }
};

/// A rule that goes back to the value it had is another change for who reads it, and one that never leaves it is none.
void goingBackIsAChange() {
    Graph g;
    const auto root = g.root();
    auto a = g.input<int>(root, 1);
    auto r = g.rule<int>(root, [&](Context& c) -> RuleTask {
        const int v = co_await c.read(a);
        c.give(7);
        c.give(v);
        c.give(7);
        co_return keepValue;
    });
    int runs = 0;
    bool changed = false;
    auto d = g.rule<int>(root, [&](Context& c) -> RuleTask {
        ++runs;
        const int v = co_await c.read(r);
        changed = c.hasChanged(r.id);
        co_return v;
    });
    CHECK(g.value(d) == 7 && runs == 1);
    g.set(a, 2);
    CHECK(g.value(d) == 7 && runs == 2);
    g.set(a, 7);
    CHECK(g.value(d) == 7 && runs == 2);
    CHECK(!g.isDirty(d.id));
    g.verify();
}

/// Each value is compared with the one there is, which stays if they are equal and goes at once if they are not.
void eachIsCompared() {
    Graph g;
    const auto root = g.root();
    auto a = g.input<int>(root, 1);
    std::vector<std::weak_ptr<int>> lives;
    std::vector<bool> alive;
    const auto held = [&](int n) {
        auto life = std::make_shared<int>(n);
        lives.push_back(life);
        return Held{n, life};
    };
    auto r = g.rule<Held>(root, [&](Context& c) -> RuleTask {
        const int v = co_await c.read(a);
        c.give(held(v));
        c.give(held(v + 1));
        alive.push_back(!lives[lives.size() - 2].expired());
        c.give(held(v + 1));
        alive.push_back(!lives.back().expired());
        co_return keepValue;
    });
    CHECK(g.value(r).n == 2 && Held::comparisons == 2);
    CHECK(alive == std::vector<bool>({false, false}) && !lives[1].expired());
    g.set(a, 2);
    CHECK(g.value(r).n == 3 && Held::comparisons == 5);
    // The first was equal to the one from before, which stayed until the second.
    CHECK(lives[1].expired() && lives[3].expired() && !lives[4].expired());
    g.verify();
}

/// What looks at a part of the value runs only if that part was another one for a while.
void partsGoBackToo() {
    Graph g;
    const auto root = g.root();
    auto a = g.input<int>(root, 1);
    auto r = g.rule<Pair>(root, [&](Context& c) -> RuleTask {
        const int v = co_await c.read(a);
        c.give(Pair{0, v});
        c.give(Pair{0, 0});
        co_return keepValue;
    });
    auto x = g.offset<Pair, int>(root, r, offsetof(Pair, x)), y = g.offset<Pair, int>(root, r, offsetof(Pair, y));
    int ofX = 0, ofY = 0;
    auto p = g.rule<int>(root, [&](Context& c) -> RuleTask { ++ofX; co_return co_await c.read(x); });
    auto q = g.rule<int>(root, [&](Context& c) -> RuleTask { ++ofY; co_return co_await c.read(y); });
    CHECK(g.value(p) == 0 && g.value(q) == 0 && ofX == 1 && ofY == 1);
    g.set(a, 2);
    CHECK(g.value(p) == 0 && g.value(q) == 0 && ofX == 1 && ofY == 2);
    g.verify();
}

/// Who needs the attribute before its rule ends has what it gave last.
void seenHalfway() {
    Graph g;
    const auto root = g.root();
    auto a = g.input<int>(root, 1);
    Attribute<int> r;
    std::vector<int> seen;
    auto q = g.rule<int>(root, [&](Context& c) -> RuleTask { seen.push_back(co_await c.read(r)); co_return seen.back(); });
    r = g.rule<int>(root, [&](Context& c) -> RuleTask {
        const int v = co_await c.read(a);
        c.give(v * 10);
        co_await c.read(q);
        c.give(v * 100);
        co_return keepValue;
    });
    CHECK(g.value(r) == 100 && seen == std::vector<int>({10}));
    // The other one is brought up to date first now, and has what there was from before.
    g.set(a, 2);
    CHECK(g.value(r) == 200 && seen.back() == 100);
}
}

int main() {
    goingBackIsAChange();
    eachIsCompared();
    partsGoBackToo();
    seenHalfway();
}
