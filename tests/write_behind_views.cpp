#include "rules/context.h"
#include "tests/check.h"
// A rule that has read a view changes what is behind it: it ends up to date, unless a rule in between has to run.
namespace {
using namespace atg;

struct Pair {
    int x, y;
    bool operator==(const Pair&) const = default;
};

void behindAnInput() {
    Graph g;
    auto root = g.root();
    auto p = g.input<Pair>(root, {1, 2});
    auto x = g.offset<Pair, int>(root, p, offsetof(Pair, x));
    auto i = g.indirect(root, x), j = g.indirect(root, i);
    auto b = g.input<int>(root, 1);
    auto same = g.rule<int>(root, [&](Context& c) -> RuleTask { co_return (co_await c.read(b)) / 100; });
    bool writes = true, changed = false;
    int runs = 0, others = 0;
    auto r = g.rule<int>(root, [&](Context& c) -> RuleTask {
        ++runs;
        const int v = (co_await c.read(j)) + (co_await c.read(same));
        changed = c.hasChanged(j.id);
        if (writes) g.withoutUpdate([&] { g.set(p, {g.stored(p).x + 1, 0}); });
        co_return v;
    });
    auto other = g.rule<int>(root, [&](Context& c) -> RuleTask { ++others; co_return co_await c.read(x); });
    auto above = g.rule<int>(root, [&](Context& c) -> RuleTask { co_return (co_await c.read(r)) + (co_await c.read(j)); });
    CHECK(g.value(other) == 1);
    CHECK(g.value(r) == 1 && !g.isDirty(r.id) && g.isDirty(other.id));
    CHECK(g.value(r) == 1 && runs == 1);
    CHECK(g.value(j) == 2 && g.value(other) == 2 && others == 2);
    CHECK(g.value(above) == 3 && !g.isDirty(above.id) && runs == 1);

    // It does not run for the value that it left behind the view, nor does it say later that it changed.
    g.set(b, 2);
    CHECK(g.isDirty(r.id) && g.value(r) == 1 && runs == 1);
    writes = false;
    g.set(p, {2, 5});
    CHECK(g.value(r) == 1 && runs == 1);
    g.set(b, 100);
    CHECK(g.value(r) == 3 && runs == 2 && !changed);

    // It hears of the next one.
    g.set(p, {7, 5});
    CHECK(g.isDirty(r.id) && g.value(r) == 8 && runs == 3 && changed);
    CHECK(g.value(above) == 15 && g.value(other) == 7);
    g.verify();
}

void behindARule() {
    Graph g;
    auto root = g.root();
    auto a = g.input<int>(root, 1);
    auto p = g.rule<Pair>(root, [&](Context& c) -> RuleTask { co_return Pair{co_await c.read(a), 0}; });
    auto x = g.offset<Pair, int>(root, p, offsetof(Pair, x));
    auto r = g.rule<int>(root, [&](Context& c) -> RuleTask {
        const int v = co_await c.read(x);
        if (v < 3) g.withoutUpdate([&] { g.set(a, v + 1); });
        co_return v;
    });
    CHECK(g.value(r) == 1 && g.isDirty(p.id) && g.isDirty(r.id));
    CHECK(g.value(r) == 2 && g.isDirty(r.id));
    CHECK(g.value(r) == 3 && !g.isDirty(r.id));
    g.verify();
}

void anotherSource() {
    Graph g;
    auto root = g.root();
    auto a = g.input<int>(root, 1), b = g.input<int>(root, 10), on = g.input<int>(root, 0);
    auto view = g.indirect(root, a);
    auto source = g.rule<int>(root, [&](Context& c) -> RuleTask {
        const int v = co_await c.read(on);
        g.withoutUpdate([&] { g.setSource(view.id, v ? b.id : a.id); });
        co_return v;
    });
    enum { nothing, redirects, needsAnother } then = redirects;
    int runs = 0;
    auto r = g.rule<int>(root, [&](Context& c) -> RuleTask {
        ++runs;
        const int v = co_await c.read(view);
        if (then == redirects) g.withoutUpdate([&] { g.setSource(view.id, b.id); });
        if (then == needsAnother) g.withoutUpdate([&] { g.set(on, 1); });
        then = nothing;
        co_return v;
    });
    CHECK(g.value(r) == 1 && !g.isDirty(r.id));
    CHECK(g.value(r) == 1 && g.value(view) == 10 && runs == 1);
    g.set(b, 11);
    CHECK(g.value(r) == 11 && runs == 2);

    // What gives the view its source has to run, and it does when the view is needed.
    g.setDependency(view.id, source.id);
    CHECK(g.value(r) == 1);
    then = needsAnother;
    g.set(a, 2);
    CHECK(g.value(r) == 2 && g.isDirty(source.id) && !g.isDirty(r.id));
    CHECK(g.value(view) == 11 && !g.isDirty(source.id));
    CHECK(g.value(r) == 11);
    g.verify();
}
}

int main() {
    behindAnInput();
    behindARule();
    anotherSource();
}
