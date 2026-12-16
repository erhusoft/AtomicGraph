#include "rules/context.h"
#include "tests/check.h"
// Exercises update cancellation and preservation of the prior value.
int main() {
    atg::Graph g;
    auto a = g.input<int>(g.root(), 10);
    bool cancel = false, innerSaw = false, outerBefore = true, outerAfter = false;
    int parentRuns = 0;
    auto inner = g.rule<int>(g.root(), [&](atg::Context& c) -> atg::RuleTask {
        auto value = co_await c.read(a);
        if (cancel) g.cancelUpdate();
        innerSaw = g.updateWasCancelled();
        co_return value + 1;
    });
    auto outer = g.rule<int>(g.root(), [&](atg::Context& c) -> atg::RuleTask {
        ++parentRuns; outerBefore = g.updateWasCancelled();
        auto value = co_await c.read(inner);
        outerAfter = g.updateWasCancelled(); co_return value * 2;
    });
    cancel = true;
    CHECK(g.value(outer) == 22);
    CHECK(!outerBefore && outerAfter && innerSaw && g.isDirty(outer.id));
    cancel = false;
    CHECK(g.value(outer) == 22 && !g.isDirty(outer.id));
    auto before = parentRuns;
    g.set(a, 20); cancel = true;
    CHECK(g.value(outer) == 22 && parentRuns == before);
    cancel = false;
    CHECK(g.value(outer) == 42 && parentRuns == before + 1);
    rejects([&] { g.cancelUpdate(); });
    rejects([&] { g.updateWasCancelled(); });
}
