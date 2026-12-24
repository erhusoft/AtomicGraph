#include "rules/context.h"
#include "tests/check.h"
#include <cstddef>
#include <stdexcept>
#include <vector>
// What an indirect attribute follows when its source goes, and what who reads it gets to know.
namespace {
using namespace atg;

struct Pair {
    int x, y;
    bool operator==(const Pair&) const = default;
};
struct Nested {
    int before;
    Pair pair;
    bool operator==(const Nested&) const = default;
};

template<class F> bool fails(F f) {
    try { f(); } catch (const std::logic_error&) { return true; }
    return false;
}

/// An indirect attribute given a part of a value follows the value: the part may go.
void aPartGoes() {
    Graph g;
    auto root = g.root(), s = g.makeSubgraph(root);
    auto a = g.input<int>(root, 1);
    auto p = g.input<Nested>(root, {0, {5, 6}});
    auto pair = g.offset<Nested, Pair>(s, p, offsetof(Nested, pair));
    auto y = g.offset<Pair, int>(s, pair, offsetof(Pair, y));
    auto i = g.indirect(root, a), first = g.indirect(root, y);
    int runs = 0;
    auto r = g.rule<int>(root, [&](Context& c) -> RuleTask { ++runs; co_return co_await c.read(i); });
    g.setSource(i.id, y.id);
    CHECK(g.value(r) == 6 && g.source(i.id) == y.id && g.value(first) == 6);
    g.invalidate(s);
    CHECK(!g.isDirty(r.id) && g.source(i.id) == p.id && g.value(i) == 6);
    g.verify();

    // Only what changes in the part counts.
    g.set(p, {1, {7, 6}});
    CHECK(g.value(r) == 6 && runs == 1);
    g.set(p, {1, {7, 8}});
    CHECK(g.value(r) == 8 && runs == 2 && g.value(first) == 8);

    // The first source is remembered in the same way.
    g.setSource(first.id, a.id);
    CHECK(g.value(first) == 1);
    g.resetSource(first.id);
    CHECK(g.value(first) == 8 && g.source(first.id) == p.id);
    g.verify();
}

/// Without what it follows it goes back to its first source. That is no news for who read it.
void theSourceGoes() {
    Graph g;
    auto root = g.root(), s = g.makeSubgraph(root);
    auto a = g.input<int>(root, 1);
    auto p = g.input<Pair>(s, {5, 6});
    auto y = g.offset<Pair, int>(root, p, offsetof(Pair, y));
    auto i = g.indirect(root, a), j = g.indirect(root, i);
    int runs = 0;
    auto r = g.rule<int>(root, [&](Context& c) -> RuleTask { ++runs; co_return co_await c.read(j); });
    g.setSource(i.id, y.id);
    CHECK(g.value(r) == 6);
    g.invalidate(s);
    CHECK(!g.isDirty(r.id) && g.value(r) == 6 && runs == 1);
    CHECK(g.source(i.id) == a.id && g.value(i) == 1 && g.value(j) == 1);
    CHECK(!g.isDirty(r.id) && g.value(r) == 6);
    g.set(a, 2);
    CHECK(g.isDirty(r.id) && g.value(r) == 2 && runs == 2);
    g.verify();
}

/// With no first source either it follows nothing, until it is given another one.
void nothingIsLeft() {
    Graph g;
    auto root = g.root(), s = g.makeSubgraph(root);
    auto a = g.input<int>(s, 1), other = g.input<int>(root, 0), b = g.input<int>(root, 2);
    auto i = g.indirect(root, a);
    int runs = 0;
    auto r = g.rule<int>(root, [&](Context& c) -> RuleTask {
        ++runs;
        co_return (co_await c.read(other)) == 0 ? co_await c.read(i) : -1;
    });
    CHECK(g.value(r) == 1);
    g.set(a, 3);
    g.invalidate(s);
    CHECK(!g.source(i.id) && g.isDirty(r.id));
    CHECK(g.value(r) == 1 && runs == 1 && !g.isDirty(r.id)); // It keeps what it had.
    CHECK(fails([&] { (void)g.value(i); }));
    g.verify();
    g.resetSource(i.id);
    CHECK(!g.source(i.id) && g.isDirty(r.id) && g.value(r) == 1 && runs == 1);
    g.setSource(i.id, b.id);
    CHECK(g.isDirty(r.id) && g.value(r) == 2 && runs == 2);
    g.setSource(i.id, {}); // The same as going back to the first one.
    CHECK(!g.source(i.id));
    g.set(other, 1);
    CHECK(g.value(r) == -1 && runs == 3);
    g.verify();
}

/// Going back to the first source makes who reads it run again, also when it was there already. The same source does not.
void resetAndSameSource() {
    Graph g;
    auto root = g.root();
    auto a = g.input<int>(root, 1);
    auto p = g.input<Pair>(root, {5, 6});
    auto y = g.offset<Pair, int>(root, p, offsetof(Pair, y)), same = g.offset<Pair, int>(root, p, offsetof(Pair, y));
    auto x = g.offset<Pair, int>(root, p, offsetof(Pair, x));
    auto i = g.indirect(root, a);
    int runs = 0;
    auto r = g.rule<int>(root, [&](Context& c) -> RuleTask { ++runs; co_return co_await c.read(i); });
    CHECK(g.value(r) == 1);
    g.resetSource(i.id);
    CHECK(g.isDirty(r.id) && g.value(r) == 1 && runs == 2);
    g.setSource(i.id, a.id);
    CHECK(!g.isDirty(r.id));
    g.setSource(i.id, y.id);
    CHECK(g.value(r) == 6 && runs == 3);
    g.setSource(i.id, same.id); // Another attribute for the same part.
    CHECK(!g.isDirty(r.id) && g.source(i.id) == same.id);
    g.setSource(i.id, x.id);
    CHECK(g.isDirty(r.id) && g.value(r) == 5 && runs == 4);
}

/// The first source may have come to follow the attribute that would go back to it.
void noLoopOnTheWayBack() {
    Graph g;
    auto root = g.root(), s = g.makeSubgraph(root);
    auto a = g.input<int>(root, 1), b = g.input<int>(s, 2);
    auto j = g.indirect(root, a), i = g.indirect(root, j);
    auto r = g.rule<int>(root, [&](Context& c) -> RuleTask { co_return co_await c.read(j); });
    g.setSource(i.id, b.id);
    g.setSource(j.id, i.id);
    CHECK(g.value(r) == 2);
    CHECK(fails([&] { g.resetSource(i.id); }));
    CHECK(g.source(i.id) == b.id && g.value(j) == 2);
    g.invalidate(s);
    CHECK(!g.source(i.id) && g.source(j.id) == i.id && g.value(r) == 2);
    g.setSource(i.id, a.id);
    CHECK(g.value(r) == 1);
    g.verify();
}

/// A dependency is brought up to date first, and is no reason to run by itself.
void theDependencyChanges() {
    Graph g;
    auto root = g.root();
    auto a = g.input<int>(root, 1), k = g.input<int>(root, 1);
    auto h = g.rule<int>(root, [&](Context& c) -> RuleTask { co_return co_await c.read(k); });
    auto i = g.indirect(root, a);
    int runs = 0;
    auto r = g.rule<int>(root, [&](Context& c) -> RuleTask { ++runs; co_return co_await c.read(i); });
    CHECK(g.value(r) == 1);
    g.setDependency(i.id, h.id); // It has never run.
    CHECK(g.isDirty(r.id) && g.value(r) == 1 && runs == 1 && !g.isDirty(h.id));
    g.setDependency(i.id, {});
    CHECK(!g.isDirty(r.id));
    g.setDependency(i.id, h.id);
    CHECK(!g.isDirty(r.id));
    g.set(k, 2);
    CHECK(g.isDirty(r.id) && g.value(r) == 1 && runs == 1);
    g.verify();
}

/// A rule that moves something else is out of date if something that it had read follows nothing by then.
void anotherMovesMeanwhile() {
    Graph g;
    auto root = g.root(), s = g.makeSubgraph(root);
    auto a = g.input<int>(s, 1), b = g.input<int>(root, 2), c0 = g.input<int>(root, 3);
    auto i = g.indirect(root, a), j = g.indirect(root, c0);
    int runs = 0;
    auto r = g.rule<int>(root, [&](Context& c) -> RuleTask {
        if (++runs == 1) co_return co_await c.read(i);
        if (runs == 2) g.setSource(j.id, b.id);
        co_return -runs;
    });
    CHECK(g.value(r) == 1);
    g.invalidate(s);
    g.invalidateValue(r.id);
    CHECK(g.value(r) == -2 && g.isDirty(r.id));
    CHECK(g.value(r) == -2 && !g.isDirty(r.id) && runs == 2);
}
}

int main() {
    aPartGoes();
    theSourceGoes();
    nothingIsLeft();
    resetAndSameSource();
    noLoopOnTheWayBack();
    theDependencyChanges();
    anotherMovesMeanwhile();
}
