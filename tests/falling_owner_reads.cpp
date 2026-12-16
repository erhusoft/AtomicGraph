#include "rules/context.h"
#include "tests/check.h"
#include <string>
#include <vector>
// A rule whose owner subgraph is being invalidated (deferred) still runs when it is read directly: by a dynamic read
// from a running rule, by an external read, prefetch or update, and on its very first read. Only the pre-pass over a
// reader's recorded inputs skips it (see falling_owner_frames.cpp). Each case mirrors a native AttributeGraph probe
// on macOS 15.8.3 (Subgraph.invalidate inside beginDeferringSubgraphInvalidation, or from a rule during an update).
namespace {
struct Fixture {
    atg::Graph g;
    atg::Id doomed = g.makeSubgraph(g.root());
    atg::Attribute<int> src = g.input<int>(g.root(), 1);
    std::vector<std::string> log;
    int leafRuns = 0;
    atg::Attribute<int> leaf = g.rule<int>(doomed, [this](atg::Context& c) -> atg::RuleTask {
        ++leafRuns;
        log.push_back(g.isValid(doomed) ? "leaf" : "leaf-falling");
        co_return (co_await c.read(src)) + 100;
    });
};
}
int main() {
    {   // Dynamic read through a recorded edge: the pre-pass skips `leaf`, the read inside the body runs it.
        Fixture f;
        int readerRuns = 0;
        auto reader = f.g.rule<int>(f.g.root(), [&](atg::Context& c) -> atg::RuleTask {
            ++readerRuns;
            f.log.push_back("reader");
            co_return (co_await c.read(f.leaf)) + 1000;
        });
        CHECK(f.g.value(reader) == 1101);
        auto outer = f.g.beginDeferringInvalidation();
        f.g.invalidate(f.doomed);
        CHECK(!f.g.isValid(f.doomed));
        f.g.set(f.src, 2);
        f.log.clear();
        CHECK(f.g.value(reader) == 1102);   // red before the fix: 1101, `leaf` kept its stale value
        CHECK(f.leafRuns == 2 && readerRuns == 2);
        CHECK((f.log == std::vector<std::string>{"reader", "leaf-falling"}));
        CHECK(!f.g.isDirty(f.leaf.id) && f.g.value(f.leaf) == 102 && f.leafRuns == 2);
        f.g.endDeferringInvalidation(outer);
    }
    {   // Dynamic read without a recorded edge.
        Fixture f;
        f.g.set(f.src, 0);
        auto reader = f.g.rule<int>(f.g.root(), [&](atg::Context& c) -> atg::RuleTask {
            auto s = co_await c.read(f.src);
            if (!s) co_return -1;
            co_return (co_await c.read(f.leaf)) + 1000;
        });
        CHECK(f.g.value(reader) == -1 && f.g.value(f.leaf) == 100 && f.leafRuns == 1);
        auto outer = f.g.beginDeferringInvalidation();
        f.g.invalidate(f.doomed);
        f.g.set(f.src, 2);
        CHECK(f.g.value(reader) == 1102 && f.leafRuns == 2);
        f.g.endDeferringInvalidation(outer);
    }
    {   // External read: the rule runs once and stays clean until the next write (see invalid_owner_dirty.cpp).
        Fixture f;
        CHECK(f.g.value(f.leaf) == 101);
        auto outer = f.g.beginDeferringInvalidation();
        f.g.invalidate(f.doomed);
        f.g.set(f.src, 2);
        CHECK(f.g.value(f.leaf) == 102 && f.leafRuns == 2);   // red before the fix: 101, no run
        CHECK(f.g.value(f.leaf) == 102 && f.leafRuns == 2);
        f.g.set(f.src, 3);
        CHECK(f.g.value(f.leaf) == 103 && f.leafRuns == 3);
        f.g.endDeferringInvalidation(outer);
    }
    {   // Prefetch outside any update (native AGGraphPrefetchValue and AGGraphUpdateValue both run it).
        Fixture f;
        CHECK(f.g.value(f.leaf) == 101);
        auto outer = f.g.beginDeferringInvalidation();
        f.g.invalidate(f.doomed);
        f.g.set(f.src, 2);
        f.g.prefetchValue(f.leaf.id);
        CHECK(f.leafRuns == 2 && !f.g.isDirty(f.leaf.id) && f.g.value(f.leaf) == 102);
        f.g.endDeferringInvalidation(outer);
    }
    {   // A rule never evaluated before its owner started falling still produces its first value.
        Fixture f;
        auto outer = f.g.beginDeferringInvalidation();
        f.g.invalidate(f.doomed);
        CHECK(f.g.value(f.leaf) == 101 && f.leafRuns == 1);   // red before the fix: no value
        f.g.endDeferringInvalidation(outer);
    }
    {   // A falling target whose input is a dirty rule of the same falling subgraph: the pre-pass skips the input
        // and the read inside the body runs it.
        Fixture f;
        int upperRuns = 0;
        auto upper = f.g.rule<int>(f.doomed, [&](atg::Context& c) -> atg::RuleTask {
            ++upperRuns;
            f.log.push_back("upper");
            co_return (co_await c.read(f.leaf)) * 2;
        });
        CHECK(f.g.value(upper) == 202);
        auto outer = f.g.beginDeferringInvalidation();
        f.g.invalidate(f.doomed);
        f.g.set(f.src, 2);
        f.log.clear();
        CHECK(f.g.value(upper) == 204 && upperRuns == 2 && f.leafRuns == 2);
        CHECK((f.log == std::vector<std::string>{"upper", "leaf-falling"}));
        f.g.endDeferringInvalidation(outer);
    }
}
