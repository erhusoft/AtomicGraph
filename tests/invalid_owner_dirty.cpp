#include "rules/context.h"
#include "tests/check.h"
// A rule whose owner subgraph is being invalidated (deferred) runs when an external read reaches it, which clears
// its dirty bit; a later write therefore announces it as dirty again. Native AttributeGraph (macOS 15.8.3) runs the
// rule on that read and again after the next write. The transition-1..3 double announcements came from the reader
// pre-pass, which skips a falling producer (falling_owner_frames.cpp), not from this read.
int main() {
    atg::Graph g;
    auto src = g.input<int>(g.root(), 1);
    auto owner = g.makeSubgraph();
    int runs = 0;
    auto r = g.rule<int>(owner, [&](atg::Context& c) -> atg::RuleTask {
        ++runs;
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
    CHECK(g.value(r) == 3 && runs == 2 && !g.isDirty(r.id));
    g.set(src, 3);
    CHECK(dirtyMarks == 2);
    CHECK(g.value(r) == 4 && runs == 3);
    g.endDeferringInvalidation(outer);
}
