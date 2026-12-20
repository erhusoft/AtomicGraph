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

    // 2. Native AG 15.8.3 cancellation state rules:
    //    - Cancellation clears ValueState::pending (force) while keeping dirty=true.
    //    - Input edges retain changed/seen when cancelled.
    {
        // 2a. First-eval cancelled chain C -> R -> O keeps fresh edges changed, so when C
        //     later produces the same value, R and O still re-run once and clean.
        atg::Graph g2;
        int ecC = 0, ecR = 0, ecO = 0;
        auto src = g2.input<int>(g2.root(), 5);
        auto c = g2.rule<int>(g2.root(), [&](atg::Context& ctx) -> atg::RuleTask {
            ++ecC;
            int v = co_await ctx.read(src);
            if (v == 7 && ecC > 1) { g2.cancelUpdate(); co_return atg::keepValue; }
            co_return v + 10;
        });
        auto r = g2.rule<int>(g2.root(), [&](atg::Context& ctx) -> atg::RuleTask {
            ++ecR;
            co_return (co_await ctx.read(c)) * 3;
        });
        auto o = g2.rule<int>(g2.root(), [&](atg::Context& ctx) -> atg::RuleTask {
            ++ecO;
            co_return (co_await ctx.read(r)) * 3;
        });
        CHECK(g2.value(c) == 15 && ecC == 1);
        g2.set(src, 7);
        CHECK(g2.value(o) == 135 && ecC == 2 && ecR == 1 && ecO == 1);
        CHECK(g2.isDirty(c.id) && g2.isDirty(r.id) && g2.isDirty(o.id));
        CHECK(!atg::hasFlag(g2.valueState(c.id), atg::ValueState::pending));
        CHECK(!atg::hasFlag(g2.valueState(r.id), atg::ValueState::pending));
        CHECK(!atg::hasFlag(g2.valueState(o.id), atg::ValueState::pending));
        g2.set(src, 5); // Same value 15 as before
        CHECK(g2.value(o) == 135 && ecC == 3 && ecR == 2 && ecO == 2);
        CHECK(!g2.isDirty(c.id) && !g2.isDirty(r.id) && !g2.isDirty(o.id));

        // 2b. Re-eval cancelled chain: when C later produces the same value, R and O clean without re-running.
        g2.set(src, 7);
        CHECK(g2.value(o) == 135 && ecC == 4 && ecR == 2 && ecO == 2);
        CHECK(g2.isDirty(o.id));
        g2.set(src, 5);
        CHECK(g2.value(o) == 135 && ecC == 5 && ecR == 2 && ecO == 2);
        CHECK(!g2.isDirty(o.id));

        // 2c. Repeated reads while input truly changed keep re-running and cancelling.
        g2.set(src, 7);
        CHECK(g2.value(c) == 15 && ecC == 6 && g2.isDirty(c.id));
        CHECK(g2.value(c) == 15 && ecC == 7 && g2.isDirty(c.id));

        // 2d. invalidateValue() without input change: cancel clears pending (force), so
        //     the second read cleans C without re-running its body.
        g2.set(src, 5);
        CHECK(g2.value(c) == 15 && ecC == 8 && !g2.isDirty(c.id));
        g2.set(src, 7);
        // Prime with an input that equals 7 on initial run, then invalidateValue.
        atg::Graph g3;
        int ecD = 0;
        auto s3 = g3.input<int>(g3.root(), 7);
        auto c3 = g3.rule<int>(g3.root(), [&](atg::Context& ctx) -> atg::RuleTask {
            ++ecD;
            int v = co_await ctx.read(s3);
            if (v == 7 && ecD > 1) { g3.cancelUpdate(); co_return atg::keepValue; }
            co_return 100;
        });
        CHECK(g3.value(c3) == 100 && ecD == 1);
        g3.invalidateValue(c3.id);
        CHECK(atg::hasFlag(g3.valueState(c3.id), atg::ValueState::pending));
        CHECK(g3.value(c3) == 100 && ecD == 2);
        CHECK(g3.isDirty(c3.id) && !atg::hasFlag(g3.valueState(c3.id), atg::ValueState::pending));
        CHECK(g3.value(c3) == 100 && ecD == 2 && !g3.isDirty(c3.id));
    }
}
