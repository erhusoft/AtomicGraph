// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  context_callbacks.cpp
//
// What the contexts of a graph are told, how often, and what they can do then. A context is told of the first change that
// comes from another one until something is read from outside, and its update callback runs as if in an update.
#include "atomicgraph/atg_c.h"
#include "rules/context.h"
#include "subgraphs/context.h"
#include "tests/check.h"
#include <string>
#include <vector>

using namespace atg;

namespace {
using Log = std::vector<std::string>;
Attribute<int> copy(Graph& g, Id owner, Attribute<int> source) {
    return g.rule<int>(owner, [source](Context& c) -> RuleTask { co_return co_await c.read(source); });
}

/// The first change is told, and the next ones only after a read from outside. Nothing else counts as one.
void toldOncePerRead() {
    Graph g;
    auto shared = g.makeSharedContext();
    const auto theirs = shared->makeSubgraph(g.root());
    const auto a = g.input<int>(g.root(), 1), alone = g.input<int>(g.root(), 1);
    const auto r = copy(g, theirs, a), reader = copy(g, theirs, r);
    std::vector<Id> told;
    g.setFlags(reader.id, 1);
    shared->setInvalidationCallback([&](Id id) { told.push_back(id); });
    g.updateSubgraph(theirs, 1);
    g.set(a, 2);
    CHECK(told.empty());
    CHECK(g.value(reader) == 2);
    g.set(a, 3);
    CHECK((told == std::vector<Id>{a.id}));
    // Neither a pass of a subgraph, nor another rule, nor a write begins again.
    g.updateSubgraph(theirs, 1);
    g.set(a, 4);
    (void)copy(g, g.root(), a);
    g.updateSubgraph(theirs, 1);
    g.set(a, 5);
    CHECK(told.size() == 1);
    // Whatever is read does.
    CHECK(g.value(alone) == 1);
    g.updateSubgraph(theirs, 1);
    g.set(a, 6);
    CHECK(told.size() == 2);
}

/// Each one is told of what is not its own, the one that the graph has from the start too.
void eachOneIsTold() {
    Graph g;
    auto second = g.makeSharedContext(), third = g.makeSharedContext();
    const auto s1 = g.makeSubgraph(), s2 = second->makeSubgraph(g.root()), s3 = third->makeSubgraph(g.root());
    const auto a = g.input<int>(s2, 1);
    const auto r1 = copy(g, s1, a), r2 = copy(g, s2, a), r3 = copy(g, s3, a);
    // A context is told of what some rule reads there.
    const auto readers = {copy(g, s1, r1), copy(g, s2, r2), copy(g, s3, r3)};
    Log told;
    g.defaultContext().setInvalidationCallback([&](Id) { told.push_back("1"); });
    second->setInvalidationCallback([&](Id) { told.push_back("2"); });
    third->setInvalidationCallback([&](Id) { told.push_back("3"); });
    for (auto reader : readers) CHECK(g.value(reader) == 1);
    g.set(a, 2);
    CHECK((told == Log{"3", "1"}));
}

/// A part that nobody reads is not a reader of the rule that it is a part of.
void aPartIsNoReader() {
    Graph g;
    auto shared = g.makeSharedContext();
    const auto theirs = shared->makeSubgraph(g.root());
    const auto a = g.input<int>(g.root(), 1);
    const auto r = copy(g, theirs, a);
    const auto part = g.offset<int, int>(theirs, r, 0);
    int told = 0;
    shared->setInvalidationCallback([&](Id) { ++told; });
    CHECK(g.value(part) == 1);
    g.set(a, 2);
    CHECK(told == 0);
    const auto reader = copy(g, theirs, part);
    CHECK(g.value(reader) == 2);
    g.set(a, 3);
    CHECK(told == 1);
}

/// Told in the middle of a rule, what the callback reads is not an input of it.
void toldInARule() {
    Graph g;
    auto shared = g.makeSharedContext();
    const auto theirs = shared->makeSubgraph(g.root());
    const auto x = g.input<int>(g.root(), 1), y = g.input<int>(g.root(), 2), z = g.input<int>(g.root(), 3);
    const auto view = g.indirect<int>(g.root(), x);
    const auto r = copy(g, theirs, view), reader = copy(g, theirs, r);
    CHECK(g.value(reader) == 1);
    int seen = 0;
    shared->setInvalidationCallback([&](Id) {
        CHECK(!g.currentAttribute());
        seen = g.value(z);
    });
    const auto w = g.rule<int>(g.root(), [&](Context& c) -> RuleTask {
        g.setSource(view.id, y.id);
        CHECK(g.currentAttribute());
        co_return co_await c.read(x);
    });
    CHECK(g.value(w) == 1 && seen == 3);
    CHECK((g.inputs(w.id) == std::vector<Id>{x.id}));
}

/// What a write causes may end the context that is told, or that of what is written.
void endedWhenTold() {
    for (const bool writer : {true, false}) {
        Graph g;
        auto mine = g.makeSharedContext(), theirs = g.makeSharedContext();
        const auto s = mine->makeSubgraph(g.root()), t = theirs->makeSubgraph(g.root());
        const auto a = g.input<int>(s, 1);
        const auto r = copy(g, t, a), reader = copy(g, t, r);
        CHECK(g.value(reader) == 1);
        theirs->setInvalidationCallback([&](Id) { (writer ? mine : theirs)->invalidate(); });
        g.set(a, 2);
        CHECK(g.isLive(s) == !writer && g.isLive(t) == writer);
        g.verify();
    }
}

/// Reads in an update callback are not transactions, and what it invalidates goes later.
void updateCallbacksRunAsInAnUpdate() {
    Graph g;
    auto shared = g.makeSharedContext();
    const auto doomed = g.makeSubgraph(), other = g.makeSubgraph();
    const auto x = g.input<int>(g.root(), 1);
    const auto r = copy(g, g.root(), x);
    Log log;
    g.onInvalidate(doomed, [&] { log.push_back("gone"); });
    shared->setUpdateCallback([&] {
        const auto transactions = g.counter(CounterQueryType::transactions);
        CHECK(g.counter(CounterQueryType::threadUpdating) == 1);
        CHECK(shared->counter(CounterQueryType::contextThreadUpdating) == 0 && !g.currentAttribute());
        CHECK(shared->counter(CounterQueryType::contextNeedsUpdate) == 0);
        CHECK(g.value(r) == 1 && g.counter(CounterQueryType::transactions) == transactions);
        g.invalidate(doomed);
        CHECK(!g.isValid(doomed) && g.isLive(doomed));
        log.push_back("updated");
    });
    shared->setNeedsUpdate();
    CHECK(g.counter(CounterQueryType::needsUpdate) == 1 && g.counter(CounterQueryType::contextNeedsUpdate) == 0);
    CHECK(g.value(x) == 1 && log.empty());
    CHECK(g.value(r) == 1);
    CHECK((log == Log{"updated"}));
    CHECK(g.counter(CounterQueryType::threadUpdating) == 0);
    g.invalidate(other);
    CHECK((log == Log{"updated", "gone"}));
}

/// One that was already waiting runs once, however many ask for it. One that had run runs again.
void updateCallbacksThatAskForOthers() {
    Graph g;
    auto shared = g.makeSharedContext();
    const auto x = g.input<int>(g.root(), 1);
    const auto r = copy(g, g.root(), x);
    Log log;
    g.defaultContext().setUpdateCallback([&] {
        log.push_back("1");
        if (log.size() == 1) shared->setNeedsUpdate();
    });
    shared->setUpdateCallback([&] {
        log.push_back("2");
        if (log.size() == 2) g.setNeedsUpdate();
    });
    g.setNeedsUpdate();
    shared->setNeedsUpdate();
    (void)g.value(r);
    CHECK((log == Log{"1", "2", "1"}));
    CHECK(!g.needsUpdate());
}

/// One that fails is not called again for the same request, and the ones after it still wait.
void anUpdateCallbackThatFails() {
    Graph g;
    auto shared = g.makeSharedContext();
    const auto r = copy(g, g.root(), g.input<int>(g.root(), 1));
    Log log;
    g.defaultContext().setUpdateCallback([&] {
        log.push_back("1");
        throw std::runtime_error("no");
    });
    shared->setUpdateCallback([&] { log.push_back("2"); });
    g.setNeedsUpdate();
    shared->setNeedsUpdate();
    rejects([&] { (void)g.value(r); });
    CHECK(g.needsUpdate() && g.counter(CounterQueryType::threadUpdating) == 0);
    CHECK(g.value(r) == 1);
    CHECK((log == Log{"1", "2"}));
}

/// What each view depends on has an update of its own, from the outside in, before the one of what they follow.
void whatViewsDependOnAsksForUpdates() {
    Graph g;
    Log log;
    bool stop = false;
    const auto a = g.input<int>(g.root(), 1);
    const auto rule = [&](const char* name, bool asks) {
        return g.rule<int>(g.root(), [&, a, name, asks](Context& c) -> RuleTask {
            const int v = co_await c.read(a);
            log.push_back(name);
            if (asks) g.setNeedsUpdate();
            if (asks && stop) g.cancelUpdate();
            co_return v;
        });
    };
    const auto d = rule("d", true), e = rule("e", true), x = rule("x", false);
    const auto i = g.indirect(g.root(), x), j = g.indirect(g.root(), i);
    g.setDependency(i.id, d.id);
    g.setDependency(j.id, e.id);
    g.defaultContext().setUpdateCallback([&] { log.push_back("updated"); });
    CHECK(g.value(j) == 1);
    CHECK((log == Log{"e", "updated", "d", "updated", "x"}));
    log.clear();
    CHECK(g.value(j) == 1);
    CHECK(log.empty());
    // One that is cancelled runs only once for each read, and does not stop what comes next.
    stop = true;
    g.set(a, 2);
    CHECK(g.value(j) == 2);
    CHECK((log == Log{"e", "updated", "d", "updated", "x"}));
    CHECK(g.isDirty(d.id) && g.isDirty(e.id) && !g.isDirty(x.id));
    log.clear();
    // For a rule that reads them they are all part of its update.
    stop = false;
    const auto r = copy(g, g.root(), j);
    CHECK(g.value(r) == 2);
    CHECK((log == Log{"e", "d"}));
    CHECK(g.needsUpdate());
    g.verify();
}

/// Who is told of an update may end the graph, or the subgraph of the view that is being read.
void aViewThatGoesBeforeItIsRead() {
    for (const bool whole : {false, true}) {
        Graph g;
        const auto s = g.makeSubgraph(g.root());
        const auto a = g.input<int>(g.root(), 1), x = copy(g, g.root(), a);
        const auto d = copy(g, s, a);
        const auto i = g.indirect(s, x);
        g.setDependency(i.id, d.id);
        g.defaultContext().setUpdateCallback([&] { if (whole) g.invalidate(); else g.invalidate(s); });
        g.setNeedsUpdate();
        // A subgraph that ends meanwhile still is there for this read.
        if (whole) rejects([&] { (void)g.value(i); });
        else CHECK(g.value(i) == 1 && !g.isValid(s) && g.value(x) == 1);
    }
}

/// An indirect with a dependency begins an update when it is read, though there is nothing to run.
void anIndirectWithADependency() {
    Graph g;
    const auto x = g.input<int>(g.root(), 1), y = g.input<int>(g.root(), 2);
    const auto view = g.indirect<int>(g.root(), x), outer = g.indirect<int>(g.root(), view);
    int updates = 0;
    g.defaultContext().setUpdateCallback([&] { ++updates; });
    const auto transactions = g.counter(CounterQueryType::transactions);
    g.setNeedsUpdate();
    CHECK(g.value(outer) == 1 && updates == 0);
    g.setDependency(view.id, y.id);
    CHECK(g.value(outer) == 1 && updates == 1);
    g.setNeedsUpdate();
    CHECK(g.value(outer) == 1 && updates == 2);
    CHECK(g.counter(CounterQueryType::transactions) == transactions);
}

/// A context ends alone, the one of the start too, and the last one takes the graph with it.
void contextsEndOneByOne() {
    Graph g;
    auto shared = g.makeSharedContext();
    const auto mine = g.makeSubgraph(), theirs = shared->makeSubgraph(g.root());
    const auto a = g.input<int>(theirs, 1);
    g.defaultContext().invalidate();
    CHECK(!g.isLive(mine) && g.isLive(theirs) && !g.isInvalidated() && g.value(a) == 1);
    rejects([&] { g.defaultContext().setNeedsUpdate(); });
    shared->invalidate();
    CHECK(g.isInvalidated());

    // It may be the last one that an update callback ends.
    Graph h;
    auto late = h.makeSharedContext();
    const auto r = copy(h, h.root(), h.input<int>(h.root(), 1));
    int called = 0;
    h.defaultContext().setUpdateCallback([&] { h.invalidate(); });
    late->setUpdateCallback([&] { ++called; });
    h.setNeedsUpdate();
    late->setNeedsUpdate();
    h.updateSubgraph(h.root());
    CHECK(h.isInvalidated() && called == 0 && !h.contains(r.id));
}

/// In C, a write tells that it changed something though the attribute ends in the callback that it causes.
void aWriteThatEndsWhatIsWritten() {
    atg_graph_t* g = nullptr;
    atg_context_t *mine = nullptr, *again = nullptr, *theirs = nullptr;
    CHECK(atg_graph_create(&g) == ATG_OK);
    CHECK(atg_graph_get_context(nullptr, &mine) == ATG_ERR_INVALID_ARG && atg_graph_get_context(g, nullptr) == ATG_ERR_INVALID_ARG);
    CHECK(atg_graph_get_context(g, &mine) == ATG_OK && atg_graph_get_context(g, &again) == ATG_OK);
    CHECK(atg_context_create_shared(g, &theirs) == ATG_OK);
    std::uint64_t first = 0, second = 0, other = 0;
    CHECK(atg_context_get_counter(mine, ATG_COUNTER_CONTEXT_ID, &first) == ATG_OK);
    CHECK(atg_context_get_counter(again, ATG_COUNTER_CONTEXT_ID, &second) == ATG_OK);
    CHECK(atg_context_get_counter(theirs, ATG_COUNTER_CONTEXT_ID, &other) == ATG_OK);
    CHECK(first == second && first != other);
    atg_context_destroy(again);

    atg_subgraph_id_t root = ATG_SUBGRAPH_NIL, s = ATG_SUBGRAPH_NIL, t = ATG_SUBGRAPH_NIL;
    CHECK(atg_graph_root_subgraph(g, &root) == ATG_OK);
    CHECK(atg_subgraph_create(g, root, &s) == ATG_OK && atg_context_create_subgraph(theirs, root, &t) == ATG_OK);
    atg_type_id_t type = 0;
    atg_type_desc_t description{};
    description.struct_size = sizeof(description);
    description.size = sizeof(int);
    description.align = alignof(int);
    description.flags = ATG_TYPE_FLAG_POD;
    CHECK(atg_type_register(g, &description, &type) == ATG_OK);
    int value = 1;
    atg_attr_id_t a = ATG_ATTR_NIL, view = ATG_ATTR_NIL, reader = ATG_ATTR_NIL;
    CHECK(atg_attr_create_input(g, s, type, ATG_COMPARE_BITWISE, &value, &a) == ATG_OK);
    CHECK(atg_attr_create_indirect(g, t, a, sizeof(int), &view) == ATG_OK);
    CHECK(atg_attr_create_indirect(g, t, view, sizeof(int), &reader) == ATG_OK);
    CHECK(atg_context_set_invalidation_callback(theirs, [](atg_attr_id_t, void* context) {
        CHECK(atg_context_invalidate(static_cast<atg_context_t*>(context)) == ATG_OK);
    }, mine, nullptr) == ATG_OK);
    int seen = 0;
    CHECK(atg_attr_get_value(g, reader, type, &seen) == ATG_OK && seen == 1);
    bool changed = false;
    value = 2;
    CHECK(atg_attr_set_value(g, a, type, &value, &changed) == ATG_OK && changed);
    bool valid = true;
    CHECK(atg_subgraph_is_valid(g, s, &valid) == ATG_OK && !valid);
    atg_context_destroy(theirs);
    atg_context_destroy(mine);
    atg_graph_destroy(g);
}
}

void theContextOfASubgraph() {
    Graph g;
    auto second = g.makeSharedContext(), third = g.makeSharedContext();
    const auto mine = g.makeSubgraph(g.root()), hers = second->makeSubgraph(), his = third->makeSubgraph(hers);
    CHECK(g.contextID(g.root()) == g.defaultContext().contextID() && g.contextID(mine) == g.contextID(g.root()));
    CHECK(g.contextID(hers) == second->contextID() && g.contextID(his) == third->contextID());
    third.reset();
    CHECK(g.contextID(hers) == second->contextID());
    rejects([&] { g.contextID(his); });
}

int main() {
    theContextOfASubgraph();
    toldOncePerRead();
    eachOneIsTold();
    aPartIsNoReader();
    toldInARule();
    endedWhenTold();
    updateCallbacksRunAsInAnUpdate();
    updateCallbacksThatAskForOthers();
    anUpdateCallbackThatFails();
    anIndirectWithADependency();
    whatViewsDependOnAsksForUpdates();
    aViewThatGoesBeforeItIsRead();
    contextsEndOneByOne();
    aWriteThatEndsWhatIsWritten();
}
