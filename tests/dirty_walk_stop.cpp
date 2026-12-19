#include "rules/context.h"
#include "tests/check.h"

// Native (AttributeGraph 15.8.3, verified with a framework probe) stops the dirty
// walk at already-dirty nodes: only newly dirtied nodes and main-thread flag
// transitions continue the walk. A clean reader beyond an already-dirty node is
// therefore NOT marked by a propagation whose walk reaches the already-dirty node
// first; it re-validates on demand when read (its input version moved).
//
// Topology: m reads s and t; n reads m; q reads n. Getting n dirty while q stays
// clean, then invalidating through m, exposes the walk-stop: native leaves q clean,
// while a walk that descends through the already-dirty n would mark it.
int main() {
    atg::Graph g;
    auto root = g.root();
    auto s = g.input<int>(root, 0);
    auto t = g.input<int>(root, 0);
    auto m = g.rule<int>(root, [s, t](atg::Context& c) -> atg::RuleTask {
        co_return (co_await c.read(s)) + (co_await c.read(t)) + 1;
    });
    auto n = g.rule<int>(root, [m](atg::Context& c) -> atg::RuleTask {
        co_return (co_await c.read(m)) + 1;
    });
    auto q = g.rule<int>(root, [n](atg::Context& c) -> atg::RuleTask {
        co_return (co_await c.read(n)) + 1;
    });
    CHECK(g.value(m) == 1 && g.value(n) == 2 && g.value(q) == 3); // Warm.

    // One write marks the whole chain (every node newly dirty; both engines walk it).
    g.set(s, 10);
    CHECK(g.isDirty(m.id) && g.isDirty(n.id) && g.isDirty(q.id));
    CHECK(g.value(m) == 11); // m re-evaluates and cleans.
    CHECK(g.isDirty(n.id) && g.isDirty(q.id));
    CHECK(g.value(q) == 13); // q pulls n: both re-evaluate and clean.
    CHECK(g.value(m) == 11); // m stays clean.
    // State: m, n, q clean; p... none; t still 0.

    // Invalidate s without changing it: m is newly dirtied; the walk then reaches
    // the CLEAN n and q, so both get marked (newly dirtied; native walks them too).
    g.invalidateValue(s.id);
    CHECK(g.isDirty(m.id) && g.isDirty(n.id) && g.isDirty(q.id));
    CHECK(g.value(m) == 11);
    CHECK(g.value(q) == 13);

    // Now make n dirty while q stays clean: change s, evaluate m and n but not q...
    g.set(s, 20);
    CHECK(g.value(n) == 22); // Pulls m (21) and n (22); q stays dirty.
    // q is dirty here, so instead clean q and re-dirty only up to n via t:
    CHECK(g.value(q) == 23);
    CHECK(!g.isDirty(n.id) && !g.isDirty(q.id));
    g.set(t, 5);
    CHECK(g.isDirty(m.id) && g.isDirty(n.id) && g.isDirty(q.id));
    CHECK(g.value(m) == 26); // 20 + 5 + 1; m clean.
    CHECK(g.isDirty(n.id) && g.isDirty(q.id));
    CHECK(g.value(n) == 27); // Pulls m (26): n = 27 clean; q stays dirty.
    CHECK(g.isDirty(q.id) && !g.isDirty(n.id));

    // The walk-stop case: invalidate s. The walk marks the already-dirty... no: m is
    // clean, so m is newly dirtied and the walk continues into n. n is ALREADY dirty,
    // so native stops there and q (clean) is never reached or marked.
    g.invalidateValue(s.id);
    CHECK(g.isDirty(m.id));       // m newly dirtied by the invalidation.
    CHECK(g.isDirty(n.id));       // n was already dirty: no transition, stays dirty.
    CHECK(!g.isDirty(q.id));      // Native leaves q clean: the walk stopped at n.
    CHECK(g.value(q) == 28);      // q re-validates lazily: n stays 27, q = 28.
    CHECK(!g.isDirty(n.id) && !g.isDirty(q.id));

    return 0;
}
