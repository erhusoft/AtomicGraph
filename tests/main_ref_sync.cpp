// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  main_ref_sync.cpp
//  Created by erhusoft on 2026-12-19.

#include "rules/context.h"
#include "subgraphs/graph.h"
#include <cstdio>
#include <cstdlib>
#include <memory>
#include <string>
#include <vector>

#define CHECK(cond)                                                                                \
    do {                                                                                           \
        if (!(cond)) {                                                                             \
            std::fprintf(stderr, "%s:%d: CHECK FAILED: %s\n", __FILE__, __LINE__, #cond);          \
            std::exit(EXIT_FAILURE);                                                               \
        }                                                                                          \
    } while (0)

namespace {
struct NonPodBox {
    std::shared_ptr<int> ptr;
    bool operator==(const NonPodBox& o) const {
        if (!ptr && !o.ptr) return true;
        if (!ptr || !o.ptr) return false;
        return *ptr == *o.ptr;
    }
};
static_assert(!std::is_trivially_copyable_v<NonPodBox>);
static_assert(std::is_trivially_copyable_v<int>);
} // namespace

int main() {
    // 1. ValueState mainThread / mainRef / requiresMainThread bit parity with Apple AG 15.8.3.
    {
        atg::Graph g;
        auto sg = g.root();

        auto extInt = g.input<int>(sg, 1);
        auto extBox = g.input<NonPodBox>(sg, NonPodBox{std::make_shared<int>(1)});

        // External inputs never start with mainRef or requiresMainThread.
        CHECK(!atg::hasFlag(g.valueState(extInt.id), atg::ValueState::mainRef));
        CHECK(!atg::hasFlag(g.valueState(extBox.id), atg::ValueState::mainRef));

        auto mtInt = g.rule<int>(sg, [extInt](atg::Context& c) -> atg::RuleTask {
            co_return (co_await c.read(extInt)) + 1;
        });
        g.requireMainThread(mtInt.id, true);

        auto mtBox = g.rule<NonPodBox>(sg, [extInt](atg::Context& c) -> atg::RuleTask {
            int v = co_await c.read(extInt);
            co_return NonPodBox{std::make_shared<int>(v + 1)};
        });
        g.requireMainThread(mtBox.id, true);

        CHECK(g.value(mtInt) == 2);
        CHECK(*g.value(mtBox).ptr == 2);

        // Declared main-thread POD rule: mainThread | requiresMainThread, NO mainRef.
        auto sMtInt = g.valueState(mtInt.id);
        CHECK(atg::hasFlag(sMtInt, atg::ValueState::mainThread));
        CHECK(atg::hasFlag(sMtInt, atg::ValueState::requiresMainThread));
        CHECK(!atg::hasFlag(sMtInt, atg::ValueState::mainRef));

        // Declared main-thread non-POD rule: mainThread | mainRef | requiresMainThread.
        auto sMtBox = g.valueState(mtBox.id);
        CHECK(atg::hasFlag(sMtBox, atg::ValueState::mainThread));
        CHECK(atg::hasFlag(sMtBox, atg::ValueState::mainRef));
        CHECK(atg::hasFlag(sMtBox, atg::ValueState::requiresMainThread));

        // Non-MT non-POD reader inherits mainRef even without syncMainRef.
        auto focusBox = g.rule<NonPodBox>(sg, [mtBox](atg::Context& c) -> atg::RuleTask {
            co_return co_await c.read(mtBox);
        });
        CHECK(*g.value(focusBox).ptr == 2);
        auto sFocus = g.valueState(focusBox.id);
        CHECK(atg::hasFlag(sFocus, atg::ValueState::mainRef));
        CHECK(!atg::hasFlag(sFocus, atg::ValueState::mainThread));
        CHECK(!atg::hasFlag(sFocus, atg::ValueState::requiresMainThread));

        // 2-hop POD reader reading focusBox with syncMainRef gains requiresMainThread (not mainThread yet)
        // and observes ChangedValueFlags::requiresMainThread.
        atg::ChangedValueFlags observedFlags = atg::ChangedValueFlags::none;
        auto syncReader = g.rule<int>(sg, [focusBox, &observedFlags](atg::Context& c) -> atg::RuleTask {
            auto cv = co_await c.readChanged(focusBox, atg::ValueOptions::inputOptionsSyncMainRef);
            observedFlags = cv.flags;
            co_return *cv.value.ptr + 1;
        });
        CHECK(g.value(syncReader) == 3);
        CHECK(atg::hasFlag(observedFlags, atg::ChangedValueFlags::changed));
        CHECK(atg::hasFlag(observedFlags, atg::ChangedValueFlags::requiresMainThread));
        auto sSync = g.valueState(syncReader.id);
        CHECK(atg::hasFlag(sSync, atg::ValueState::requiresMainThread));
        CHECK(!atg::hasFlag(sSync, atg::ValueState::mainThread));
        CHECK(!atg::hasFlag(sSync, atg::ValueState::mainRef));

        // Reading a POD main-thread rule with syncMainRef does NOT set requiresMainThread.
        atg::ChangedValueFlags podFlags = atg::ChangedValueFlags::none;
        auto podSyncReader = g.rule<int>(sg, [mtInt, &podFlags](atg::Context& c) -> atg::RuleTask {
            auto cv = co_await c.readChanged(mtInt, atg::ValueOptions::inputOptionsSyncMainRef);
            podFlags = cv.flags;
            co_return cv.value + 1;
        });
        CHECK(g.value(podSyncReader) == 3);
        CHECK(!atg::hasFlag(podFlags, atg::ChangedValueFlags::requiresMainThread));
        CHECK(!atg::hasFlag(g.valueState(podSyncReader.id), atg::ValueState::requiresMainThread));
    }

    // 2. Diamond dirty-order parity (exact navigation-1 index 12607 scenario):
    //    - Before mtBox ever invalidates syncR: syncR has reqMT=true, mainThread=false,
    //      so root -> M, P1, B -> syncR does NOT re-traverse already-dirty M (P2 runs before L).
    //    - After mtBox invalidates syncR and syncR cleans: syncR retains mainThread=true
    //      (because reqMT=true), while focusBox and M clear mainThread=false.
    //    - On the next root invalidation: syncR propagates mainThread into already-dirty M,
    //      so L is dirtied immediately after syncR (before P2).
    {
        atg::Graph g;
        auto sg = g.root();

        auto root = g.input<int>(sg, 1);
        auto prodIn = g.input<int>(sg, 100);
        auto b = g.rule<int>(sg, [root](atg::Context& c) -> atg::RuleTask {
            co_return (co_await c.read(root)) + 1;
        });
        auto mtProd = g.rule<NonPodBox>(sg, [prodIn](atg::Context& c) -> atg::RuleTask {
            int v = co_await c.read(prodIn);
            co_return NonPodBox{std::make_shared<int>(v * 10)};
        });
        g.requireMainThread(mtProd.id, true);
        auto focus = g.rule<NonPodBox>(sg, [mtProd](atg::Context& c) -> atg::RuleTask {
            co_return co_await c.read(mtProd);
        });
        auto syncR = g.rule<int>(sg, [b, focus](atg::Context& c) -> atg::RuleTask {
            int bv = co_await c.read(b);
            auto fv = co_await c.read(focus, atg::ValueOptions::inputOptionsSyncMainRef);
            co_return bv + *fv.ptr;
        });
        auto m = g.rule<int>(sg, [root, syncR](atg::Context& c) -> atg::RuleTask {
            int rv = co_await c.read(root);
            int sv = co_await c.read(syncR);
            co_return rv + sv;
        });
        auto l = g.rule<int>(sg, [m](atg::Context& c) -> atg::RuleTask {
            co_return (co_await c.read(m)) + 1;
        });
        auto p1 = g.rule<int>(sg, [root](atg::Context& c) -> atg::RuleTask {
            co_return (co_await c.read(root)) + 10;
        });
        auto p2 = g.rule<int>(sg, [p1](atg::Context& c) -> atg::RuleTask {
            co_return (co_await c.read(p1)) + 1;
        });

        // Slot order on root: B (slot 0), P1 (slot 1), M (slot 2)
        // Reverse iteration marks M, P1, B and pushes M, P1, B -> pops B, P1, M.
        CHECK(g.value(b) == 2);
        CHECK(g.value(p2) == 12);
        CHECK(g.value(l) == 1004);

        std::vector<atg::Id> dirtied;
        auto traceId = g.addTrace([&](const atg::TraceEvent& ev) {
            if (ev.kind == atg::TraceEventKind::markDirty && ev.changed) dirtied.push_back(ev.primary);
        });

        // Walk 1: syncR has reqMT=true, mainThread=false -> P2 before L.
        dirtied.clear();
        g.set(root, 2);
        CHECK((dirtied == std::vector<atg::Id>{m.id, p1.id, b.id, syncR.id, p2.id, l.id}));

        // Clean everything, then run a prodIn (MT) invalidation + clean cycle.
        CHECK(g.value(l) == 1006);
        CHECK(g.value(p2) == 13);
        g.set(prodIn, 101);
        CHECK(atg::hasFlag(g.valueState(syncR.id), atg::ValueState::mainThread));
        CHECK(atg::hasFlag(g.valueState(m.id), atg::ValueState::mainThread));
        CHECK(g.value(l) == 1016);
        // After clean: syncR keeps mainThread (reqMT=true), focus and M clear it.
        CHECK(!atg::hasFlag(g.valueState(focus.id), atg::ValueState::mainThread));
        CHECK(atg::hasFlag(g.valueState(syncR.id), atg::ValueState::mainThread));
        CHECK(!atg::hasFlag(g.valueState(m.id), atg::ValueState::mainThread));

        // Walk 2: syncR now has mainThread=true -> pushes already-dirty M -> L before P2!
        dirtied.clear();
        g.set(root, 3);
        CHECK((dirtied == std::vector<atg::Id>{m.id, p1.id, b.id, syncR.id, l.id, p2.id}));

        g.removeTrace(traceId);
    }

    // What needs the main thread goes on through a view that something else reached before.
    for (const bool mainFirst : {false, true}) {
        atg::Graph g;
        const auto sg = g.root();
        const auto a = g.input<int>(sg, 1);
        const auto m = g.rule<int>(sg, [a](atg::Context& c) -> atg::RuleTask { co_return co_await c.read(a); });
        g.requireMainThread(m.id, true);
        const auto x = g.rule<int>(sg, [=](atg::Context& c) -> atg::RuleTask {
            const int first = co_await c.read(mainFirst ? m : a);
            co_return first + co_await c.read(mainFirst ? a : m);
        });
        const auto i = g.indirect(sg, x), j = g.indirect(sg, i);
        const auto through = [&](atg::Attribute<int> view) {
            return g.rule<int>(sg, [view](atg::Context& c) -> atg::RuleTask { co_return co_await c.read(view); });
        };
        const auto r = through(i), q = through(j);
        for (int v = 2; v < 5; ++v) {
            CHECK(g.value(r) == 2 * v - 2 && g.value(q) == 2 * v - 2);
            for (const auto id : {x.id, r.id, q.id}) CHECK(!atg::hasFlag(g.valueState(id), atg::ValueState::mainThread));
            g.set(a, v);
            for (const auto id : {m.id, x.id, r.id, q.id}) CHECK(atg::hasFlag(g.valueState(id), atg::ValueState::mainThread));
        }
        g.verify();
    }

    return 0;
}
