#include "rules/context.h"
#include "tests/check.h"
// A node whose owner subgraph is being invalidated (deferred) keeps its dirty bit when an update reaches it.
// Native does not clear it: a later write does not announce the node as dirty a second time.
// Found by the transition-1..3 replays (nodes 1127 and 1172 were announced dirty twice).
int main() {
    atg::Graph g;
    auto src = g.input<int>(g.root(), 1);
    auto owner = g.makeSubgraph();
    auto r = g.rule<int>(owner, [=](atg::Context& c) -> atg::RuleTask {
        co_return (co_await c.read(src)) + 1;
    });
    CHECK(g.value(r) == 2);
    int dirtyMarks = 0;
    g.addTrace([&](const atg::TraceEvent& e) {
        if (e.kind == atg::TraceEventKind::markDirty && e.primary == r.id && e.changed) ++dirtyMarks;
    });
    auto outer = g.beginDeferringInvalidation();
    g.invalidate(owner);
    CHECK(!g.isValid(owner) && g.contains(r.id));
    g.set(src, 2);
    CHECK(dirtyMarks == 1);
    try { (void)g.value(r); } catch (...) {}
    g.set(src, 3);
    CHECK(dirtyMarks == 1);   // red before the fix: the update cleared the bit and the write marked it again
    g.endDeferringInvalidation(outer);
}
