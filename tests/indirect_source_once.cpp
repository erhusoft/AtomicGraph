#include "rules/context.h"
#include "tests/check.h"

// An indirect frame brings its source up to date once. When the source's own run dirties one of its inputs, the
// source stays dirty; the indirect then stays dirty too and its reader is left as out of date as what it reads,
// instead of the indirect pushing its source again in the same update (SwiftAttributeGraph `sourceUpdated`).
int main() {
    atg::Graph graph;
    const auto root = graph.root();
    const auto x = graph.input<int>(root, 0);
    const auto y = graph.input<int>(root, 0);
    int innerRuns = 0, upperRuns = 0, outerRuns = 0;
    const auto mid = graph.rule<int>(root, [y](atg::Context& ctx) -> atg::RuleTask {
        co_return co_await ctx.read(y);
    });
    const auto inner = graph.rule<int>(root, [&graph, &innerRuns, x, y, mid](atg::Context& ctx) -> atg::RuleTask {
        ++innerRuns;
        const int a = co_await ctx.read(x);
        const int b = co_await ctx.read(mid);
        // Like a body that leaves the update to write a value, which dirties one of this rule's own inputs.
        const auto token = graph.clearUpdate();
        graph.set(y, a);
        graph.setUpdate(token);
        (void)b;
        // The value never changes, so upper and outer do not run while inner is left dirty.
        co_return 0;
    });
    const auto upper = graph.rule<int>(root, [&upperRuns, inner](atg::Context& ctx) -> atg::RuleTask {
        ++upperRuns;
        co_return co_await ctx.read(inner);
    });
    const auto forward = graph.indirect(root, upper);
    const auto outer = graph.rule<int>(root, [&outerRuns, forward](atg::Context& ctx) -> atg::RuleTask {
        ++outerRuns;
        co_return co_await ctx.read(forward);
    });

    CHECK(graph.value(outer) == 0);
    CHECK(innerRuns == 1 && upperRuns == 1 && outerRuns == 1);
    CHECK(!graph.isDirty(outer.id));

    graph.set(x, 1);
    // inner runs once and leaves mid dirty (y changed during its run), so inner stays dirty. Its value did not change:
    // upper does not run and stays dirty, the indirect does not push upper again, and outer stays dirty too.
    CHECK(graph.value(outer) == 0);
    CHECK(innerRuns == 2);
    CHECK(upperRuns == 1);
    CHECK(outerRuns == 1);
    CHECK(graph.isDirty(inner.id));
    CHECK(graph.isDirty(upper.id));
    CHECK(graph.isDirty(outer.id));

    // The next update finishes the work: mid and inner run again and everything ends clean.
    CHECK(graph.value(outer) == 0);
    CHECK(innerRuns == 3);
    CHECK(upperRuns == 1);
    CHECK(outerRuns == 1);
    CHECK(!graph.isDirty(inner.id));
    CHECK(!graph.isDirty(upper.id));
    CHECK(!graph.isDirty(outer.id));
    graph.verify();
}
