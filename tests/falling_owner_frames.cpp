#include "rules/context.h"
#include "tests/check.h"
// Native (UpdateStack::update) checks whether a producer's subgraph is valid only when a reader is about to push
// it: a dirty producer whose subgraph is being invalidated is not updated and the reader must re-run. A frame that
// is already on the update stack keeps running even if its subgraph starts falling while its inputs update.
// Found by the teardown-1..3 replays (matchedGeometryEffect source removed while the target survives).
int main() {
    atg::Graph g;
    auto trigger = g.input<int>(g.root(), 0);
    auto doomed = g.makeSubgraph(g.root());
    int geometryRuns = 0, sharedRuns = 0;
    auto info = g.rule<int>(g.root(), [&](atg::Context& c) -> atg::RuleTask {
        auto value = co_await c.read(trigger);
        if (value) g.invalidate(doomed);   // deferred: the graph is updating
        co_return value;
    });
    auto other = g.rule<int>(g.root(), [&](atg::Context& c) -> atg::RuleTask {
        co_return (co_await c.read(trigger)) * 10;
    });
    auto geometry = g.rule<int>(doomed, [&](atg::Context& c) -> atg::RuleTask {
        ++geometryRuns;
        if (co_await c.read(info)) co_return 0;   // child removed: bail out without reading `other`
        co_return co_await c.read(other);
    });
    auto phase = g.rule<int>(doomed, [&](atg::Context& c) -> atg::RuleTask {
        co_return (co_await c.read(info)) + 1;
    });
    auto shared = g.rule<int>(g.root(), [&](atg::Context& c) -> atg::RuleTask {
        ++sharedRuns;
        auto first = co_await c.read(geometry);
        co_return first + co_await c.read(phase);
    });
    CHECK(g.value(shared) == 1);
    CHECK(geometryRuns == 1 && sharedRuns == 1);
    g.set(trigger, 1);
    (void)g.value(shared);
    CHECK(!g.isValid(doomed) || !g.isLive(doomed));
    CHECK(geometryRuns == 2);   // red before the fix: the frame was dropped once `info` invalidated its owner
    CHECK(sharedRuns == 2);     // red before the fix: the dirty `phase` in the falling subgraph did not force a re-run
}
