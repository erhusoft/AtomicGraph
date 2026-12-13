#include "rules/context.h"
#include "subgraphs/context.h"
#include "tests/check.h"
#include <string>

int main() {
    // 1. Subgraph DAG inspection: isAncestor (iterative), parentCount/parent, childCount/child with tag.
    {
        atg::Graph g;
        auto a = g.makeSubgraph(g.root());
        auto b = g.makeSubgraph(a);
        auto c = g.makeSubgraph(b);
        auto d = g.makeSubgraph(g.root());
        g.addChild(d, c, 3); // Diamond DAG: c has parents b and d

        CHECK(g.isAncestor(g.root(), g.root()));
        CHECK(g.isAncestor(g.root(), c));
        CHECK(g.isAncestor(a, c));
        CHECK(g.isAncestor(b, c));
        CHECK(g.isAncestor(d, c));
        CHECK(!g.isAncestor(c, a));
        CHECK(!g.isAncestor(a, d));

        CHECK(g.parentCount(c) == 2);
        CHECK(g.parent(c, 0) == b);
        CHECK(g.parent(c, 1) == d);
        rejects([&] { (void)g.parent(c, 2); });

        CHECK(g.childCount(d) == 1);
        std::uint8_t tag = 0;
        CHECK(g.child(d, 0, &tag) == c);
        CHECK(tag == 3);
        rejects([&] { (void)g.child(d, 1); });

        // Deep chain (5,000 subgraphs) verifies iterative isAncestor without stack overflow.
        auto cur = g.root();
        for (int i = 0; i < 5000; ++i) {
            cur = g.makeSubgraph(cur);
        }
        CHECK(g.isAncestor(g.root(), cur));
        CHECK(!g.isAncestor(cur, g.root()));
    }

    // 2. Subgraph with treeOwner (Subgraph(graph:attribute:)).
    {
        atg::Graph g;
        auto ownerAttr = g.input<int>(g.root(), 7);
        auto sg = g.makeSubgraphWithTreeOwner(ownerAttr.id, g.root());
        CHECK(g.treeOwner(sg) == ownerAttr.id);
        CHECK(!g.treeOwner(g.root()));
    }

    // 3. Attribute::validate() accepts live direct and indirect attributes, rejects dead or empty handles.
    {
        atg::Graph g;
        auto sg = g.makeSubgraph(g.root());
        auto src = g.input<int>(sg, 10);
        auto ind = g.indirect<int>(g.root(), src);

        g.validate(src.id);
        g.validate(ind.id);
        rejects([&] { g.validate(atg::Id{}); });

        g.invalidate(sg);
        rejects([&] { g.validate(src.id); });
        // ind itself is still live in root even though its source died.
        g.validate(ind.id);
    }

    // 4. mutateBody mutates stored body, invalidates/propagates dirty, and emits mutateBody trace.
    {
        atg::Graph g;
        atg::TraceRecorder rec;
        (void)g.addTrace(rec.callback());

        int evals = 0;
        auto sg = g.makeSubgraph(g.root());
        auto attr = g.rule<int>(sg, [&](atg::Context& c) -> atg::RuleTask {
            (void)c;
            ++evals;
            co_return evals * 10;
        });
        g.setBody(attr.id, std::string("v1"));
        CHECK(g.value(attr) == 10);

        rec.clear();
        g.mutateBody<std::string>(attr.id, [](std::string& body) { body = "v2"; });
        CHECK(std::any_cast<const std::string&>(g.body(attr.id)) == "v2");
        CHECK(g.isDirty(attr.id));
        CHECK(g.value(attr) == 20);

        bool sawMutateBody = false;
        for (const auto& ev : rec.events()) {
            if (ev.kind == atg::TraceEventKind::mutateBody && ev.primary == attr.id) sawMutateBody = true;
        }
        CHECK(sawMutateBody);
    }

    // 5. Explicit setSource / resetSource / setDependency emit traces.
    {
        atg::Graph g;
        atg::TraceRecorder rec;
        (void)g.addTrace(rec.callback());

        auto s1 = g.input<int>(g.root(), 1);
        auto s2 = g.input<int>(g.root(), 2);
        auto dep = g.input<int>(g.root(), 3);
        auto ind = g.indirect<int>(g.root(), s1);

        rec.clear();
        g.setSource(ind.id, s2.id);
        g.setDependency(ind.id, dep.id);
        g.resetSource(ind.id);

        int setSourceCount = 0;
        int setDepCount = 0;
        for (const auto& ev : rec.events()) {
            if (ev.kind == atg::TraceEventKind::setSource && ev.primary == ind.id) ++setSourceCount;
            if (ev.kind == atg::TraceEventKind::setDependency && ev.primary == ind.id && ev.secondary == dep.id) ++setDepCount;
        }
        CHECK(setSourceCount == 2); // setSource(s2) + resetSource(s1)
        CHECK(setDepCount == 1);
    }

    return 0;
}
