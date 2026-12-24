#include "rules/context.h"
#include "tests/check.h"
#include <vector>
// After all the values of a graph are invalidated: what is read is new, also through views, and every input has changed.
namespace {
using namespace atg;

struct Pair {
    int x, y;
    bool operator==(const Pair&) const = default;
};

void viewsOfARule() {
    Graph g;
    auto root = g.root();
    auto a = g.input<int>(root, 5);
    int runs = 0, readerRuns = 0;
    auto p = g.rule<Pair>(root, [&](Context& c) -> RuleTask {
        ++runs;
        const int v = co_await c.read(a);
        co_return Pair{v / 2, v % 2};
    });
    auto x = g.offset<Pair, int>(root, p, offsetof(Pair, x)), y = g.offset<Pair, int>(root, p, offsetof(Pair, y));
    auto i = g.indirect(root, x), j = g.indirect(root, i);
    auto reader = g.rule<int>(root, [&](Context& c) -> RuleTask {
        ++readerRuns;
        const int v = co_await c.read(j);
        co_return v * 10 + co_await c.read(y);
    });
    CHECK(g.value(reader) == 21 && runs == 1);

    // The write does not get past the rule, which is already out of date.
    g.invalidateAllValues();
    g.set(a, 8);
    CHECK(g.value(j) == 4 && g.value(x) == 4 && g.value(y) == 0 && runs == 2);
    CHECK(g.value(reader) == 40 && readerRuns == 2);

    // It is the reader that finds it out.
    g.invalidateAllValues();
    g.set(a, 11);
    CHECK(g.value(reader) == 51 && runs == 3 && readerRuns == 3);

    // Or the rule, and then nothing else says that its views have to be looked at.
    g.invalidateAllValues();
    g.set(a, 12);
    CHECK(g.value(p).x == 6 && runs == 4);
    CHECK(g.value(i) == 6 && g.value(j) == 6 && g.value(y) == 0 && runs == 4);

    // Nothing is left over: a write is seen as before, and only once.
    g.set(a, 14);
    CHECK(g.value(reader) == 70 && g.value(reader) == 70 && runs == 5);
    g.verify();
}

void whatChanged() {
    Graph g;
    auto root = g.root();
    auto a = g.input<int>(root, 1), b = g.input<int>(root, 1);
    auto p = g.rule<int>(root, [&](Context& c) -> RuleTask { co_return (co_await c.read(a)) / 10; });
    auto view = g.indirect(root, b);
    std::vector<bool> changed;
    auto reader = g.rule<int>(root, [&](Context& c) -> RuleTask {
        const int sum = (co_await c.read(a)) + (co_await c.read(p)) + (co_await c.read(view));
        changed = {c.hasChanged(a.id), c.hasChanged(p.id), c.hasChanged(view.id)};
        co_return sum;
    });
    CHECK(g.value(reader) == 2);
    g.set(b, 2);
    CHECK(g.value(reader) == 3 && changed == std::vector<bool>({false, false, true}));
    // Though they give what they gave.
    g.invalidateAllValues();
    CHECK(!g.isDirty(a.id) && g.isDirty(p.id) && g.isDirty(reader.id));
    CHECK(g.value(reader) == 3 && changed == std::vector<bool>({true, true, true}));
    g.set(b, 3);
    CHECK(g.value(reader) == 4 && changed == std::vector<bool>({false, false, true}));
    g.verify();
}

void aSourceThatGoes() {
    Graph g;
    auto root = g.root();
    auto first = g.input<int>(root, 1);
    auto view = g.indirect(root, first);
    auto reader = g.rule<int>(root, [&](Context& c) -> RuleTask { co_return co_await c.read(view); });
    auto other = g.makeSubgraph();
    auto a = g.input<int>(other, 2);
    auto second = g.rule<int>(other, [&](Context& c) -> RuleTask { co_return co_await c.read(a); });
    g.setSource(view.id, second.id);
    CHECK(g.value(reader) == 2);
    g.invalidateAllValues();
    g.invalidate(other);
    CHECK(g.value(view) == 1 && g.value(reader) == 1);
    g.invalidateAllValues();
    g.set(first, 5);
    CHECK(g.value(reader) == 5);
    g.verify();
}
}

int main() {
    viewsOfARule();
    whatChanged();
    aSourceThatGoes();
}
