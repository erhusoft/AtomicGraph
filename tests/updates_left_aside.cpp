// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  updates_left_aside.cpp
//
// What is done while an update is left aside, or in the place of a rule that does not run: cancelling it, reading for it
// and passes over a subgraph.
#include "rules/context.h"
#include "tests/check.h"
#include <functional>
#include <string>
#include <vector>

using namespace atg;

namespace {
struct Fixture {
    Graph g;
    std::vector<std::string> log;
    Attribute<int> a = g.input<int>(g.root(), 1), b = g.input<int>(g.root(), 1);

    /// A rule that gives what it reads, and does something first.
    Attribute<int> rule(const char* name, Attribute<int> from, std::function<void(int)> then = {}, Id in = {}) {
        return g.rule<int>(in ? in : g.root(), [=, this](Context& c) -> RuleTask {
            const int v = co_await c.read(from);
            log.push_back(name);
            if (then) then(v);
            co_return v;
        });
    }
    void said(std::vector<std::string> expected) { CHECK(log == expected); log.clear(); g.verify(); }
    bool dependsOn(Attribute<int> reader, Attribute<int> source) const {
        for (auto id : g.inputs(reader.id)) if (id == source.id) return true;
        return false;
    }
};

void cancelledWhileLeftAside() {
    Fixture f;
    const auto r = f.rule("r", f.a, [&f](int v) {
        if (v == 2) f.g.withoutUpdate([&] { f.g.cancelUpdate(); CHECK(f.g.updateWasCancelled()); });
        CHECK(f.g.updateWasCancelled() == (v == 2));
    });
    const auto q = f.rule("q", r);
    CHECK(f.g.value(q) == 1);
    f.said({"r", "q"});
    f.g.set(f.a, 2);
    CHECK(f.g.value(r) == 2);
    CHECK(f.g.isDirty(r.id));
    CHECK(f.g.isDirty(q.id));
    f.g.set(f.a, 3);
    CHECK(f.g.value(q) == 3);
    CHECK(!f.g.isDirty(r.id));
    f.said({"r", "r", "q"});
}

void cancelledWhereThereIsNothing() {
    Fixture f;
    const auto r = f.rule("r", f.a);
    rejects([&] { f.g.cancelUpdate(); });
    rejects([&] { (void)f.g.updateWasCancelled(); });
    rejects([&] { f.g.cancelUpdateIfNeeded(); });
    const auto s = f.g.makeSubgraph();
    f.g.onInvalidate(s, [&] { rejects([&] { f.g.cancelUpdate(); }); f.log.push_back("gone"); });
    f.g.invalidate(s);
    f.said({"gone"});
    // Something is under way in an update callback, but none that can be cancelled.
    auto& context = f.g.defaultContext();
    context.setUpdateCallback([&] {
        f.g.cancelUpdate();
        rejects([&] { (void)f.g.updateWasCancelled(); });
        f.log.push_back("update");
    });
    context.setNeedsUpdate();
    CHECK(f.g.value(r) == 1);
    CHECK(!f.g.isDirty(r.id));
    f.said({"update", "r"});
}

void cancelledByTheHandler() {
    Fixture f;
    const auto m = f.rule("m", f.a), x = f.rule("x", m), y = f.rule("y", x);
    f.g.requireMainThread(m.id, true);
    CHECK(f.g.value(y) == 1);
    f.said({"m", "x", "y"});
    f.g.set(f.a, 2);
    const auto read = [&](bool before) {
        int v = 0;
        f.g.withMainThreadHandler([&](const std::function<void()>& run) {
            CHECK(!f.g.updateWasCancelled());
            if (before) { f.g.cancelUpdate(); CHECK(f.g.updateWasCancelled()); }
            run();
            // There is nothing left of the update.
            CHECK(!f.g.updateWasCancelled());
            f.g.cancelUpdate();
            CHECK(!f.g.updateWasCancelled());
        }, [&] { v = f.g.value(y); });
        return v;
    };
    CHECK(read(true) == 1);
    for (auto each : {m, x, y}) CHECK(f.g.isDirty(each.id));
    f.said({});
    CHECK(read(false) == 2);
    for (auto each : {m, x, y}) CHECK(!f.g.isDirty(each.id));
    f.said({"m", "x", "y"});
}

void readInItsPlace() {
    Fixture f;
    const auto r = f.rule("r", f.a), x = f.rule("x", f.b);
    CHECK(f.g.value(r) == 1);
    f.g.withUpdate(r.id, [&] {
        CHECK(f.g.currentAttribute() == r.id);
        CHECK(!f.g.updateWasCancelled());
        f.g.readInput(r.id, x.id);
        CHECK(f.g.currentAttribute() == r.id);
        // Another one in the middle has a cancellation of its own, which reaches this one too.
        f.g.withUpdate(x.id, [&] { CHECK(f.g.currentAttribute() == x.id); f.g.cancelUpdate(); });
        CHECK(f.g.updateWasCancelled());
    });
    CHECK(!f.g.currentAttribute());
    CHECK(!f.g.isDirty(r.id));
    CHECK(f.dependsOn(r, x));
    f.said({"r", "x"});
    f.g.set(f.b, 2);
    CHECK(f.g.isDirty(r.id));
    CHECK(f.g.value(r) == 1);
    CHECK(!f.dependsOn(r, f.b));
    f.said({"x", "r"});
    // Its rule does not read it, so it is no longer an input after one run.
    f.g.set(f.b, 3);
    CHECK(f.g.value(r) == 1);
    f.said({"x", "r"});
    CHECK(!f.dependsOn(r, x));
}

void searchedInOrder() {
    Fixture f;
    const auto r = f.rule("r", f.a);
    std::vector<Id> found;
    const auto search = [&] {
        found.clear();
        f.g.breadthFirstSearch(r.id, searchInputs, [&](Id id) { found.push_back(id); return false; });
        return found;
    };
    // The last one is read first.
    f.g.withUpdate(r.id, [&] {
        f.g.readInput(r.id, f.b.id);
        f.g.readInput(r.id, f.a.id);
        CHECK((search() == std::vector<Id>{r.id, f.a.id, f.b.id}));
    });
    CHECK((search() == std::vector<Id>{r.id, f.a.id, f.b.id}));
}

void itsRuleRunsMeanwhile() {
    Fixture f;
    const auto r = f.rule("r", f.a), q = f.rule("q", r);
    // What the rule reads by itself is as in any other run.
    f.g.withUpdate(r.id, [&] { f.g.readInput(f.rule("other", f.b).id, q.id); });
    CHECK(f.dependsOn(r, f.a));
    f.said({"r", "q"});
    f.g.set(f.a, 2);
    CHECK(f.g.value(q) == 2);
    f.said({"r", "q"});
}

void cancelsWhatItIsPartOf() {
    Fixture f;
    const auto other = f.rule("other", f.b);
    CHECK(f.g.value(other) == 1);
    const auto r = f.rule("r", f.a, [&](int) { f.g.withUpdate(other.id, [&] { f.g.cancelUpdate(); }); });
    CHECK(f.g.value(r) == 1);
    CHECK(f.g.isDirty(r.id));
    CHECK(!f.g.isDirty(other.id));
    f.said({"other", "r"});
}

void cancelledByWhatAViewDependsOn() {
    Fixture f;
    bool cancels = true;
    const auto d = f.rule("d", f.a, [&](int) { if (cancels) f.g.cancelUpdate(); }), x = f.rule("x", f.b);
    const auto view = f.g.indirect<int>(f.g.root(), x);
    f.g.setDependency(view.id, d.id);
    // To read the view goes on with what it follows, which may have no value yet.
    CHECK(f.g.value(view) == 1);
    CHECK(f.g.isDirty(d.id) && !f.g.isDirty(x.id));
    f.said({"d", "x"});
    f.g.set(f.b, 2);
    CHECK(f.g.value(view) == 2);
    f.said({"d", "x"});
    // For a rule that depends on it, it is one more of its inputs.
    cancels = false;
    const auto r = f.rule("r", view);
    CHECK(f.g.value(r) == 2);
    f.said({"d", "r"});
    cancels = true;
    f.g.set(f.a, 2);
    f.g.set(f.b, 3);
    CHECK(f.g.value(r) == 2);
    CHECK(f.g.isDirty(x.id) && f.g.isDirty(r.id));
    f.said({"d"});
}

void passesInARule() {
    Fixture f;
    const auto s = f.g.makeSubgraph(), gone = f.g.makeSubgraph();
    const auto x = f.rule("x", f.a, [&](int v) { if (v == 3) f.g.cancelUpdate(); }, s);
    f.g.setFlags(x.id, 1);
    f.g.onInvalidate(gone, [&] { f.log.push_back("gone"); });
    const auto r = f.rule("r", f.b, [&](int v) {
        if (v == 2) f.g.invalidate(gone);
        f.g.updateSubgraph(s, 1);
        CHECK(!f.g.isDirtySubgraph(s, 1));
        f.log.push_back("after");
    });
    CHECK(f.g.value(r) == 1);
    CHECK(!f.dependsOn(r, x));
    CHECK(!f.g.isDirty(x.id));
    f.said({"r", "x", "after"});
    // What ends waits for the rule, and not only for the pass.
    f.g.set(f.a, 2);
    f.g.set(f.b, 2);
    CHECK(f.g.value(r) == 2);
    f.said({"r", "x", "after"});
    f.g.updateSubgraph(s, 1);
    f.said({"gone"});
    f.g.set(f.a, 3);
    f.g.set(f.b, 3);
    CHECK(f.g.value(r) == 3);
    CHECK(f.g.isDirty(x.id));
    CHECK(f.g.isDirty(r.id));
    f.said({"r", "x", "after"});
}

/// A rule runs in a pass while what is read for it, behind a view, still has no value.
void readForItBeforeThereIsAValue() {
    Fixture f;
    const auto s = f.g.makeSubgraph(f.g.root());
    const auto r = f.g.rule<int>(s, [&](Context& c) -> RuleTask { co_return co_await c.read(f.a); });
    const auto m = f.g.rule<int>(f.g.root(), [&](Context& c) -> RuleTask {
        const int v = co_await c.read(f.a);
        f.g.updateSubgraph(s, 1);
        co_return v * 10;
    });
    const auto view = f.g.indirect(f.g.root(), m);
    f.g.setFlags(r.id, 1);
    const int now = f.g.value(f.a);
    f.g.readInput(r.id, view.id);
    CHECK(f.g.value(view) == now * 10 && f.g.value(r) == now && !f.g.isDirty(r.id));
    f.g.set(f.a, now + 1);
    CHECK(f.g.isDirty(r.id) && f.g.value(r) == now + 1 && f.g.value(view) == (now + 1) * 10);
    f.g.verify();
}
}

int main() {
    readForItBeforeThereIsAValue();
    cancelledWhileLeftAside();
    cancelledWhereThereIsNothing();
    cancelledByTheHandler();
    readInItsPlace();
    searchedInOrder();
    itsRuleRunsMeanwhile();
    cancelsWhatItIsPartOf();
    cancelledByWhatAViewDependsOn();
    passesInARule();
}
