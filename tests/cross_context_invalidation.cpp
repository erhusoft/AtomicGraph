// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  cross_context_invalidation.cpp
//  Created by erhusoft on 2026-12-19.

#include "rules/context.h"
#include "subgraphs/context.h"
#include "subgraphs/graph.h"
#include <cstddef>
#include <cstdio>
#include <cstdlib>
#include <vector>

#define CHECK(cond)                                                                                \
    do {                                                                                           \
        if (!(cond)) {                                                                             \
            std::fprintf(stderr, "%s:%d: CHECK FAILED: %s\n", __FILE__, __LINE__, #cond);          \
            std::exit(EXIT_FAILURE);                                                               \
        }                                                                                          \
    } while (0)

namespace {
struct Pair {
    int x = 0;
    int y = 0;
    bool operator==(const Pair&) const = default;
};
} // namespace

int main() {
    // 1. Multi-hop cross-context invalidation delivers the root invalidated attribute,
    //    not the immediate predecessor.
    {
        atg::Graph g;
        auto& def = g.defaultContext();
        auto shared = g.makeSharedContext();
        auto sg1 = def.makeSubgraph();
        auto sg2 = shared->makeSubgraph();

        auto a = g.input<int>(sg1, 1);
        auto b = g.rule<int>(sg1, [a](atg::Context& c) -> atg::RuleTask {
            co_return (co_await c.read(a)) + 1;
        });
        auto cNode = g.rule<int>(sg2, [b](atg::Context& c) -> atg::RuleTask {
            co_return (co_await c.read(b)) + 1;
        });
        auto dNode = g.rule<int>(sg2, [cNode](atg::Context& c) -> atg::RuleTask {
            co_return (co_await c.read(cNode)) + 1;
        });

        std::vector<atg::Id> payloads;
        shared->setInvalidationCallback([&](atg::Id id) { payloads.push_back(id); });

        CHECK(g.value(dNode) == 4);
        g.set(a, 2);
        CHECK((payloads == std::vector<atg::Id>{a.id}));
    }

    // 2. Sticky hasCrossContextInput bit + external-read epoch re-arming:
    //    - Without an external read inside the callback, a context fires once per walk.
    //    - With an external read inside the callback, each subsequent node in that context
    //      that carries a cross-context input fires again (even when reached via a same-context
    //      edge and even after the cross-context input was pruned).
    //    - A same-context root invalidation never fires the callback.
    {
        atg::Graph g;
        auto& def = g.defaultContext();
        auto shared = g.makeSharedContext();
        auto sg1 = def.makeSubgraph();
        auto sg2 = shared->makeSubgraph();

        auto a = g.input<int>(sg1, 1);
        auto cleanInG1 = g.input<int>(sg1, 50);
        auto otherExt = g.input<int>(sg1, 99);
        auto flag = g.input<int>(sg2, 0);
        auto localIn = g.input<int>(sg2, 10);

        auto n1 = g.rule<int>(sg2, [a](atg::Context& c) -> atg::RuleTask {
            co_return (co_await c.read(a)) + 1;
        });
        auto n2 = g.rule<int>(sg2, [n1, cleanInG1, flag, localIn](atg::Context& c) -> atg::RuleTask {
            int sum = (co_await c.read(n1)) + (co_await c.read(localIn));
            if ((co_await c.read(flag)) == 0) sum += co_await c.read(cleanInG1);
            co_return sum;
        });
        auto n3 = g.rule<int>(sg2, [n2](atg::Context& c) -> atg::RuleTask {
            co_return (co_await c.read(n2)) + 1;
        });

        std::vector<atg::Id> payloads;
        bool readInsideCallback = false;
        shared->setInvalidationCallback([&](atg::Id id) {
            payloads.push_back(id);
            if (readInsideCallback) (void)g.value(otherExt);
        });

        CHECK(g.value(n3) == 63);

        // Without external read in callback: deduplicated to one firing.
        readInsideCallback = false;
        payloads.clear();
        g.set(a, 2);
        CHECK(payloads.size() == 1 && payloads[0] == a.id);
        CHECK(g.value(n3) == 64);

        // With external read in callback: both n1 and n2 fire (even though cleanInG1 is untouched).
        readInsideCallback = true;
        payloads.clear();
        g.set(a, 3);
        CHECK(payloads.size() == 2 && payloads[0] == a.id && payloads[1] == a.id);
        CHECK(g.value(n3) == 65);

        // Prune cleanInG1 from n2: sticky cross-context bit remains set.
        g.set(flag, 1);
        CHECK(g.value(n3) == 15);
        payloads.clear();
        g.set(a, 4);
        CHECK(payloads.size() == 2 && payloads[0] == a.id && payloads[1] == a.id);
        CHECK(g.value(n3) == 16);

        // Same-context root invalidation never fires shared's callback.
        payloads.clear();
        g.set(localIn, 20);
        CHECK(payloads.empty());
    }

    // 3. Mutable indirects fire cross-context invalidation callbacks even when already dirty;
    //    direct already-dirty nodes do not. Nodes with offset outputs count as having outputs.
    {
        atg::Graph g;
        auto& def = g.defaultContext();
        auto shared = g.makeSharedContext();
        auto sg1 = def.makeSubgraph();
        auto sg2 = shared->makeSubgraph();

        auto a = g.input<int>(sg1, 1);
        auto otherExt = g.input<int>(sg1, 99);
        auto ind = g.indirect<int>(sg2, a);
        auto r1 = g.rule<int>(sg2, [ind](atg::Context& c) -> atg::RuleTask {
            co_return (co_await c.read(ind)) + 1;
        });
        auto r2 = g.rule<int>(sg2, [r1](atg::Context& c) -> atg::RuleTask {
            co_return (co_await c.read(r1)) + 1;
        });

        std::vector<atg::Id> payloads;
        shared->setInvalidationCallback([&](atg::Id id) {
            payloads.push_back(id);
            (void)g.value(otherExt);
        });

        CHECK(g.value(r2) == 3);
        payloads.clear();
        g.set(a, 2); // Clean -> dirty: both ind and r1 fire.
        CHECK(payloads.size() == 2);

        payloads.clear();
        g.set(a, 3); // Already dirty: mutable indirect still fires once, direct r1 does not.
        CHECK(payloads.size() == 1 && payloads[0] == a.id);

        // Direct node with only an offset output still fires when clean -> dirty.
        auto shared2 = g.makeSharedContext();
        auto sg3 = shared2->makeSubgraph();
        auto p = g.rule<Pair>(sg3, [a](atg::Context& c) -> atg::RuleTask {
            int v = co_await c.read(a);
            co_return Pair{v, v + 1};
        });
        auto off = g.offset<Pair, int>(sg3, p, offsetof(Pair, y));
        auto consumer = g.rule<int>(sg3, [off](atg::Context& c) -> atg::RuleTask {
            co_return (co_await c.read(off)) + 1;
        });
        int offsetCbCount = 0;
        shared2->setInvalidationCallback([&](atg::Id) { ++offsetCbCount; });
        CHECK(g.value(consumer) == 5);
        g.set(a, 4);
        CHECK(offsetCbCount == 1);
    }

    // 4. Explicit addInput (non-always) prunes on the next evaluation if unread,
    //    whereas withUpdate dynamic reads survive one subsequent evaluation before pruning.
    {
        atg::Graph g;
        auto a = g.input<int>(g.root(), 1);
        auto dep = g.input<int>(g.root(), 10);
        int runs = 0;
        auto r = g.rule<int>(g.root(), [a, &runs](atg::Context& c) -> atg::RuleTask {
            ++runs;
            co_return (co_await c.read(a)) + 1;
        });

        // addInput before first evaluation: pruned on the first evaluation.
        g.addInput(r.id, dep.id, false);
        g.set(dep, 11);
        CHECK(g.value(r) == 2 && runs == 1);
        g.set(dep, 12);
        CHECK(g.value(r) == 2 && runs == 1);

        // addInput on a clean rule: does not dirty it, dirties on write, then prunes on that run.
        g.addInput(r.id, dep.id, false);
        CHECK(g.value(r) == 2 && runs == 1);
        g.set(dep, 13);
        CHECK(g.value(r) == 2 && runs == 2);
        g.set(dep, 14);
        CHECK(g.value(r) == 2 && runs == 2);

        // withUpdate dynamic read survives one subsequent evaluation, then prunes.
        g.withUpdate(r.id, [&] { g.recordDynamicRead(r.id, dep.id); });
        g.set(dep, 15);
        CHECK(g.value(r) == 2 && runs == 3);
        g.set(dep, 16);
        CHECK(g.value(r) == 2 && runs == 4);
        g.set(dep, 17);
        CHECK(g.value(r) == 2 && runs == 4);

        // addInput on an ALREADY-EXISTING edge while the reader is dirty marks that edge
        // changed so the reader re-evaluates even if the invalidated producer returns the same value.
        auto sameIn = g.input<int>(g.root(), 1);
        auto sameRule = g.rule<int>(g.root(), [sameIn](atg::Context& c) -> atg::RuleTask {
            (void)(co_await c.read(sameIn));
            co_return 2;
        });
        auto existingDep = g.input<int>(g.root(), 4);
        int readerRuns = 0;
        auto reader = g.rule<int>(g.root(), [sameRule, existingDep, &readerRuns](atg::Context& c) -> atg::RuleTask {
            ++readerRuns;
            int x = co_await c.read(sameRule);
            int y = co_await c.read(existingDep);
            co_return x + y + 1;
        });
        CHECK(g.value(reader) == 7 && readerRuns == 1);
        // While clean, addInput on existing edge does not mark dirty or force re-eval.
        g.addInput(reader.id, existingDep.id, false);
        CHECK(!g.isDirty(reader.id) && g.value(reader) == 7 && readerRuns == 1);
        g.invalidateValue(sameRule.id);
        CHECK(g.value(sameRule) == 2);
        CHECK(g.value(reader) == 7 && readerRuns == 1);
        // While dirty, addInput on existing edge marks the edge changed -> forces re-eval.
        g.invalidateValue(sameRule.id);
        CHECK(g.isDirty(reader.id));
        g.addInput(reader.id, existingDep.id, false);
        CHECK(g.value(sameRule) == 2);
        CHECK(g.value(reader) == 7 && readerRuns == 2);
    }

    // 5. Mutable indirect over cross-context offset chain (matches Apple AG 15.8.3):
    //    pair (ctx1) -> off1 (ctx2) -> off2 (ctx2) -> ind1 (ctx2) -> ind2 (ctx2) -> r1 -> r2
    //    - Offsets are transparent: ind1 inherits hasCrossContextInput from pair (ctx1).
    //    - ind2's outputTarget is ind1 (same ctx2), so ind2 does not fire independently.
    //    - Clean -> dirty fires twice (ind1 and r1); already-dirty fires once (ind1 only).
    {
        atg::Graph g;
        auto& def = g.defaultContext();
        auto shared = g.makeSharedContext();
        auto sg1 = def.makeSubgraph();
        auto sg2 = shared->makeSubgraph();

        auto pair = g.input<Pair>(sg1, Pair{1, 10});
        auto dummy = g.input<int>(sg1, 99);
        auto off1 = g.offset<Pair, int>(sg2, pair, offsetof(Pair, y));
        auto off2 = g.offset<int, int>(sg2, off1, 0);
        auto ind1 = g.indirect<int>(sg2, off2);

        std::vector<atg::Id> payloads;
        shared->setInvalidationCallback([&](atg::Id id) {
            payloads.push_back(id);
            (void)g.value(dummy);
        });

        // Nothing is told until something is read from outside for the first time.
        (void)g.value(dummy);
        // Leaf indirect with no outputs does not fire.
        g.set(pair, Pair{1, 11});
        CHECK(payloads.empty());

        // Chained indirect (ind1 -> ind2, ind2 has no readers): ind1 fires even while dirty.
        auto ind2 = g.indirect<int>(sg2, ind1);
        payloads.clear();
        g.set(pair, Pair{1, 12});
        CHECK(payloads.size() == 1 && payloads[0] == pair.id);
        payloads.clear();
        g.set(pair, Pair{1, 13});
        CHECK(payloads.size() == 1 && payloads[0] == pair.id);

        // Adding direct readers r1 -> r2: clean->dirty fires twice (ind1 + r1),
        // already-dirty fires once (ind1 only, not ind2 or r1).
        auto r1 = g.rule<int>(sg2, [ind2](atg::Context& c) -> atg::RuleTask {
            co_return (co_await c.read(ind2)) + 1;
        });
        auto r2 = g.rule<int>(sg2, [r1](atg::Context& c) -> atg::RuleTask {
            co_return (co_await c.read(r1)) + 1;
        });
        CHECK(g.value(r2) == 15);

        payloads.clear();
        g.set(pair, Pair{1, 20});
        CHECK(payloads.size() == 2 && payloads[0] == pair.id && payloads[1] == pair.id);

        payloads.clear();
        g.set(pair, Pair{1, 30});
        CHECK(payloads.size() == 1 && payloads[0] == pair.id);
    }

    return 0;
}
