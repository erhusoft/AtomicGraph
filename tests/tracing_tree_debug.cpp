#include "rules/context.h"
#include "tests/check.h"
#include <algorithm>
#include <string>

int main() {
    using namespace atg;

    // 1. Tracing & Profiling
    {
        Graph g;
        TraceRecorder rec;
        auto tid = g.addTrace(rec.callback());
        g.setProfilingEnabled(true);
        CHECK(g.isProfilingEnabled());

        auto sg = g.makeSubgraph();
        auto a = g.input<int>(sg, 3);
        auto b = g.rule<int>(sg, [a](Context& c) -> RuleTask {
            co_return (co_await c.read(a)) * 4;
        });
        g.recordNamedEvent("custom.checkpoint", b.id);
        g.setNeedsUpdate();
        CHECK(g.value(b) == 12);
        g.set(a, 5);
        CHECK(g.value(b) == 20);
        g.invalidate(sg);

        auto hasKind = [&](TraceEventKind k) {
            return std::any_of(rec.events().begin(), rec.events().end(),
                               [&](const TraceEvent& e) { return e.kind == k; });
        };
        CHECK(hasKind(TraceEventKind::createSubgraph));
        CHECK(hasKind(TraceEventKind::namedEvent));
        CHECK(hasKind(TraceEventKind::setNeedsUpdate));
        CHECK(hasKind(TraceEventKind::beginUpdate));
        CHECK(hasKind(TraceEventKind::addEdge));
        CHECK(hasKind(TraceEventKind::updateAttribute));
        CHECK(hasKind(TraceEventKind::endUpdate));
        CHECK(hasKind(TraceEventKind::setValue));
        CHECK(hasKind(TraceEventKind::markDirty));
        CHECK(hasKind(TraceEventKind::invalidateSubgraph));

        auto snap = g.profileSnapshot();
        CHECK(snap.transactions == 2);
        CHECK(snap.attributes.size() == 1);
        CHECK(snap.attributes[0].id == b.id);
        CHECK(snap.attributes[0].evaluations >= 2);

        g.resetProfile();
        CHECK(g.profileSnapshot().attributes.empty());

        auto countBefore = rec.events().size();
        g.removeTrace(tid);
        g.recordNamedEvent("ignored");
        CHECK(rec.events().size() == countBefore);
    }

    // 2. Subgraph Tree recording, traversal, and invalidation cleanup
    {
        Graph g;
        g.setShouldRecordTree(true);
        CHECK(g.shouldRecordTree());

        auto sg = g.makeSubgraph();
        auto rootElem = g.beginTreeElement(sg, {}, "RootView", 1);
        auto title = g.input<std::string>(sg, "hello");
        g.addTreeValue(sg, "title", title.id, "String", 2);

        auto childElem = g.beginTreeElement(sg, title.id, "TextView", 4);
        auto upper = g.rule<std::string>(sg, [title](Context& c) -> RuleTask {
            auto s = co_await c.read(title);
            co_return s + "!";
        });
        g.endTreeElement(sg);
        g.endTreeElement(sg);
        rejects([&] { g.endTreeElement(sg); });

        CHECK(g.treeRoot(sg) == rootElem);
        CHECK(g.treeElement(rootElem).children.size() == 1);
        CHECK(g.treeElement(rootElem).children[0] == childElem);
        CHECK(g.treeElement(rootElem).values.size() == 1);
        CHECK(g.treeElement(rootElem).values[0].key == "title");
        CHECK(g.treeElement(rootElem).nodes.size() == 1);
        CHECK(g.treeElement(rootElem).nodes[0] == title.id);
        CHECK(g.treeElement(childElem).nodes.size() == 1);
        CHECK(g.treeElement(childElem).nodes[0] == upper.id);

        std::vector<std::pair<std::string, std::size_t>> visited;
        g.visitTree(sg, [&](const TreeElement& e, std::size_t depth) {
            visited.emplace_back(e.typeName, depth);
        });
        CHECK(visited.size() == 2);
        CHECK(visited[0].first == "RootView" && visited[0].second == 0);
        CHECK(visited[1].first == "TextView" && visited[1].second == 1);

        // Invalidation cleans up tree elements
        g.invalidate(sg);
        rejects([&] { (void)g.treeElement(rootElem); });
        rejects([&] { (void)g.treeElement(childElem); });
    }

    // 3. Debug Description, DOT, JSON, and SearchOptions introspection
    {
        Graph g;
        auto sg = g.makeSubgraph();
        auto x = g.input<int>(sg, 1);
        auto y = g.rule<int>(sg, [x](Context& c) -> RuleTask {
            co_return (co_await c.read(x)) + 10;
        });
        auto ind = g.indirect<int>(sg, y);
        g.setFlags(y.id, 0x04);
        CHECK(g.value(ind) == 11);
        g.set(x, 2); // y and ind become dirty

        SearchOptions dirtyOnly;
        dirtyOnly.subgraph = sg;
        dirtyOnly.onlyDirty = true;
        auto dirtyNodes = g.findAttributes(dirtyOnly);
        CHECK(dirtyNodes.size() == 2);

        SearchOptions flagged;
        flagged.flagsMask = 0x04;
        auto flaggedNodes = g.findAttributes(flagged);
        CHECK(flaggedNodes.size() == 1 && flaggedNodes[0] == y.id);

        SearchOptions indirects;
        indirects.kind = NodeKind::indirect;
        auto indirectNodes = g.findAttributes(indirects);
        CHECK(indirectNodes.size() == 1 && indirectNodes[0] == ind.id);

        auto desc = g.description();
        CHECK(desc.find("Graph(") != std::string::npos);
        CHECK(desc.find("Subgraph#") != std::string::npos);

        auto dot = g.dotDescription();
        CHECK(dot.find("digraph AtomicGraph") != std::string::npos);
        CHECK(dot.find("->") != std::string::npos);

        auto json = g.jsonDescription();
        CHECK(json.find("\"graphID\":") != std::string::npos);
        CHECK(json.find("\"nodeList\":[") != std::string::npos);
        CHECK(json.find("\"subgraphList\":[") != std::string::npos);
    }
}
