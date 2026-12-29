#include "rules/context.h"
#include "tests/check.h"
#include <chrono>
#include <string>
#include <tuple>
#include <vector>

using namespace atg;

// Native-schema trace table scenarios adapted from the Compute project's
// tracing suites (github.com/jcmosc/Compute, MIT), which run the same suites
// against Apple AttributeGraph. Each scenario pins the emission rules of one
// TraceTable slot group.
namespace {
struct Recorder {
    std::vector<Id> nodeAdded;
    std::vector<std::tuple<Id, Id, unsigned>> nodeAddEdge;
    std::vector<std::pair<Id, Id>> nodeRemoveEdge;
    std::vector<std::tuple<Id, Id, bool>> nodeSetEdgePending;
    std::vector<std::pair<Id, bool>> nodeSetDirty, nodeSetPending;
    std::vector<std::pair<Id, std::any>> nodeSetValue;
    std::vector<Id> nodeMarkValue, beginModifyNode, endModifyNode;
    std::vector<std::pair<Id, bool>> beginNodeUpdate, endNodeUpdate;
    std::vector<std::pair<Id, bool>> beginValueUpdate, endValueUpdate;
    std::vector<std::pair<Id, unsigned>> beginSubgraphUpdate;
    std::vector<Id> endSubgraphUpdate, beginGraphInvalidation, endGraphInvalidation;
    std::vector<Id> beginGraphUpdate, endGraphUpdate;
    std::vector<Id> indirectNodeAdded;
    std::vector<std::pair<Id, Id>> indirectNodeSetSource, indirectNodeSetDependency;
    std::vector<std::string> profileMark;
    std::vector<std::uint64_t> setDeadline;
    std::vector<Id> namedEvent;

    void install(Graph& g) {
        TraceTable t;
        t.nodeAdded = [this](Id id) { nodeAdded.push_back(id); };
        t.nodeAddEdge = [this](Id a, Id b, unsigned o) { nodeAddEdge.emplace_back(a, b, o); };
        t.nodeRemoveEdge = [this](Id a, Id b) { nodeRemoveEdge.emplace_back(a, b); };
        t.nodeSetEdgePending = [this](Id a, Id b, bool p) { nodeSetEdgePending.emplace_back(a, b, p); };
        t.nodeSetDirty = [this](Id a, bool d) { nodeSetDirty.emplace_back(a, d); };
        t.nodeSetPending = [this](Id a, bool p) { nodeSetPending.emplace_back(a, p); };
        t.nodeSetValue = [this](Id a, const std::any& v) { nodeSetValue.emplace_back(a, v); };
        t.nodeMarkValue = [this](Id a) { nodeMarkValue.push_back(a); };
        t.beginModifyNode = [this](Id a) { beginModifyNode.push_back(a); };
        t.endModifyNode = [this](Id a) { endModifyNode.push_back(a); };
        t.beginNodeUpdate = [this](Id a) { beginNodeUpdate.emplace_back(a, false); };
        t.endNodeUpdate = [this](Id a, bool c) { endNodeUpdate.emplace_back(a, c); };
        t.beginValueUpdate = [this](Id a) { beginValueUpdate.emplace_back(a, false); };
        t.endValueUpdate = [this](Id a, bool c) { endValueUpdate.emplace_back(a, c); };
        t.beginSubgraphUpdate = [this](Id s, std::uint64_t f) { beginSubgraphUpdate.emplace_back(s, unsigned(f)); };
        t.endSubgraphUpdate = [this](Id s) { endSubgraphUpdate.push_back(s); };
        t.beginGraphUpdate = [this]() { beginGraphUpdate.push_back(Id{}); };
        t.endGraphUpdate = [this]() { endGraphUpdate.push_back(Id{}); };
        t.beginGraphInvalidation = [this](Id a) { beginGraphInvalidation.push_back(a); };
        t.endGraphInvalidation = [this](Id a) { endGraphInvalidation.push_back(a); };
        t.indirectNodeAdded = [this](Id a) { indirectNodeAdded.push_back(a); };
        t.indirectNodeSetSource = [this](Id a, Id s) { indirectNodeSetSource.emplace_back(a, s); };
        t.indirectNodeSetDependency = [this](Id a, Id d) { indirectNodeSetDependency.emplace_back(a, d); };
        t.profileMark = [this](const char* l) { profileMark.emplace_back(l); };
        t.setDeadline = [this](std::uint64_t d) { setDeadline.push_back(d); };
        t.namedEvent = [this](NamedEventId, Id subject) { namedEvent.push_back(subject); };
        g.setTraceTable(std::move(t));
    }
    void clear() { *this = Recorder{}; }
};
} // namespace

int main() {
    using namespace atg;

    // 1. nodeAdded on creation; indirects report indirectNodeAdded instead, plus
    //    setSource/setDependency redirections.
    {
        Graph g;
        Recorder rec;
        rec.install(g);
        auto sg = g.makeSubgraph(g.root());
        CHECK(rec.nodeAdded.empty()); // The table was installed after subgraph creation.
        auto input = g.input<int>(sg, 1);
        auto rule = g.rule<int>(sg, [input](Context& c) -> RuleTask {
            co_return (co_await c.read(input)) + 1;
        });
        auto indirect = g.indirect<int>(sg, input);
        CHECK(rec.nodeAdded.size() == 2); // input + rule; indirects report separately.
        CHECK(rec.indirectNodeAdded.size() == 1);
        g.setSource(indirect.id, rule.id);
        g.setDependency(indirect.id, input.id);
        CHECK(rec.indirectNodeSetSource.size() == 1 && rec.indirectNodeSetSource[0].second == rule.id);
        CHECK(rec.indirectNodeSetDependency.size() == 1);
    }

    // 2. nodeAddEdge: explicit edges, always-enabled option bit, and implicit
    //    edges recorded during the first evaluation.
    {
        Graph g;
        Recorder rec;
        rec.install(g);
        auto sg = g.makeSubgraph(g.root());
        auto source = g.input<int>(sg, 1);
        auto destination = g.input<int>(sg, 0);
        g.addInput(destination.id, source.id);
        CHECK(rec.nodeAddEdge.size() == 1);
        CHECK(std::get<2>(rec.nodeAddEdge[0]) == 0); // No option bits.
        auto alwaysTarget = g.input<int>(sg, 0);
        g.addInput(alwaysTarget.id, source.id, true);
        CHECK(std::get<2>(rec.nodeAddEdge[1]) == traceInputAlwaysEnabled);

        auto reader = g.rule<int>(sg, [source](Context& c) -> RuleTask {
            co_return (co_await c.read(source)) + 1;
        });
        CHECK(g.value(reader) == 2);
        bool implicitEdge = false;
        for (const auto& [consumer, supply, options] : rec.nodeAddEdge) {
            if (consumer == reader.id && supply == source.id && options == 0) implicitEdge = true;
        }
        CHECK(implicitEdge);
    }

    // 3. nodeSetEdgePending: true when an edge is added to a dirty reader or its
    //    source changes; false when the update frame validates the edge.
    {
        Graph g;
        Recorder rec;
        rec.install(g);
        auto sg = g.makeSubgraph(g.root());
        auto source = g.input<int>(sg, 1);
        auto reader = g.rule<int>(sg, [source](Context& c) -> RuleTask {
            co_return (co_await c.read(source)) + 1;
        });
        CHECK(g.value(reader) == 2);
        // The initial evaluation sets the fresh edge pending and validates it within
        // the same frame: two events, matching the native initial-evaluation pattern.
        CHECK(rec.nodeSetEdgePending.size() == 2);
        CHECK(std::get<0>(rec.nodeSetEdgePending[0]) == reader.id);
        CHECK(std::get<2>(rec.nodeSetEdgePending[0]) == true);
        CHECK(std::get<2>(rec.nodeSetEdgePending[1]) == false);

        // An edge added to a clean reader is not pending.
        auto extra = g.input<int>(sg, 5);
        g.addInput(reader.id, extra.id);
        CHECK(rec.nodeSetEdgePending.size() == 2);

        rec.clear();
        g.set(source, 4);
        bool pendingTrue = false;
        for (const auto& [consumer, supply, pending] : rec.nodeSetEdgePending) {
            if (consumer == reader.id && supply == source.id && pending) pendingTrue = true;
        }
        CHECK(pendingTrue);
        rec.clear();
        CHECK(g.value(reader) == 5); // The frame validates the edge: pending false.
        bool pendingFalse = false;
        for (const auto& [consumer, supply, pending] : rec.nodeSetEdgePending) {
            if (consumer == reader.id && supply == source.id && !pending) pendingFalse = true;
        }
        CHECK(pendingFalse);
    }

    // 4. nodeRemoveEdge: body-dropped inputs and cross-subgraph invalidations are
    //    traced; always edges and same-subgraph invalidations are not. Order is
    //    reverse insertion.
    {
        Graph g;
        Recorder rec;
        rec.install(g);
        auto sg = g.makeSubgraph(g.root());
        auto source = g.input<int>(sg, 5);
        bool reads = true;
        auto reader = g.rule<int>(sg, [&](Context& c) -> RuleTask {
            if (reads) co_return (co_await c.read(source)) + 1;
            co_return 0;
        });
        g.addInput(reader.id, source.id, true); // Always edge: survives pruning.
        CHECK(g.value(reader) == 6);
        reads = false;
        g.invalidateValue(reader.id);
        CHECK(g.value(reader) == 0);
        // The always edge is never pruned. The one of the read is another.
        CHECK((rec.nodeRemoveEdge == std::vector<std::pair<Id, Id>>{{reader.id, source.id}}));
        CHECK(g.inputs(reader.id) == std::vector<Id>{source.id});

        // A dynamic edge created by the body is pruned when the body drops it.
        Graph g2;
        Recorder rec2;
        rec2.install(g2);
        auto source2 = g2.input<int>(g2.root(), 5);
        bool reads2 = true;
        auto reader2 = g2.rule<int>(g2.root(), [&](Context& c) -> RuleTask {
            if (reads2) co_return (co_await c.read(source2)) + 1;
            co_return 0;
        });
        CHECK(g2.value(reader2) == 6);
        reads2 = false;
        g2.invalidateValue(reader2.id);
        CHECK(g2.value(reader2) == 0);
        CHECK((rec2.nodeRemoveEdge == std::vector<std::pair<Id, Id>>{{reader2.id, source2.id}}));

        // Same-subgraph invalidation removes nothing; cross-subgraph removals
        // report last-added first.
        Graph g3;
        Recorder rec3;
        rec3.install(g3);
        auto together = g3.makeSubgraph(g3.root());
        auto inner1 = g3.input<int>(together, 1);
        auto inner2 = g3.input<int>(together, 2);
        auto holder = g3.input<int>(g3.root(), 0);
        g3.addInput(holder.id, inner1.id);
        g3.addInput(holder.id, inner2.id);
        g3.invalidate(together);
        CHECK((rec3.nodeRemoveEdge ==
               std::vector<std::pair<Id, Id>>{{holder.id, inner2.id}, {holder.id, inner1.id}}));
    }

    // 5. nodeSetDirty / nodeSetPending: initialized rules only; externals report
    //    nodeMarkValue instead.
    {
        Graph g;
        Recorder rec;
        rec.install(g);
        auto sg = g.makeSubgraph(g.root());
        auto initialized = g.stateful<std::string>(sg, [](Context&) -> RuleTask {
            co_return std::string("computed");
        }, std::string("initial"));
        auto cold = g.rule<int>(sg, [](Context&) -> RuleTask { co_return 1; });
        auto external = g.input<int>(sg, 3);

        g.invalidateValue(initialized.id);
        g.invalidateValue(cold.id);
        g.invalidateValue(external.id);
        CHECK(rec.nodeSetDirty.size() == 1); // Only the initialized rule.
        CHECK(rec.nodeSetDirty[0].second == true);
        CHECK(rec.nodeSetPending.size() == 1);
        CHECK(rec.nodeMarkValue.size() == 1 && rec.nodeMarkValue[0] == external.id);
    }

    // 6. nodeSetValue: creation with a value and explicit writes carry the value
    //    pointer; creation without a value does not.
    {
        Graph g;
        Recorder rec;
        rec.install(g);
        auto withValue = g.input<int>(g.root(), 42);
        CHECK(rec.nodeSetValue.size() == 1);
        // Typed access through the stored any.
        CHECK(std::any_cast<int>(rec.nodeSetValue[0].second) == 42);
        auto ruleOnly = g.rule<int>(g.root(), [](Context&) -> RuleTask { co_return 1; });
        CHECK(rec.nodeSetValue.size() == 1);
        g.set(withValue, 7);
        CHECK(rec.nodeSetValue.size() == 2);
        CHECK(std::any_cast<int>(rec.nodeSetValue[1].second) == 7);
        (void)ruleOnly;
    }

    // 7. begin/endModifyNode fire even without invalidation.
    {
        Graph g;
        Recorder rec;
        rec.install(g);
        auto rule = g.rule<std::string>(g.root(), [](Context&) -> RuleTask {
            co_return std::string("v");
        });
        CHECK(g.value(rule) == "v");
        rec.clear();
        g.mutateBody(rule.id, [](std::any& body) { body = std::string("v2"); }, false);
        CHECK(rec.beginModifyNode.size() == 1 && rec.endModifyNode.size() == 1);
    }

    // 8. begin/endNodeUpdate: a read runs one update; a cancelled prefetch ends
    //    the reader's update without a change (native indirect-dependency setup).
    {
        Graph g;
        Recorder rec;
        rec.install(g);
        auto sg = g.makeSubgraph(g.root());
        auto source = g.input<int>(sg, 42);
        auto indirect = g.indirect<int>(sg, source);
        auto depTrigger = g.input<int>(sg, 0);
        bool cancel = false;
        auto dependency = g.rule<int>(sg, [&](Context& c) -> RuleTask {
            (void)(co_await c.read(depTrigger));
            if (cancel) g.cancelUpdate();
            co_return 0;
        });
        g.setDependency(indirect.id, dependency.id);
        auto reader = g.rule<int>(sg, [indirect](Context& c) -> RuleTask {
            co_return (co_await c.read(indirect)) + 1;
        });
        CHECK(g.value(reader) == 43);
        rec.clear();
        g.set(source, 50);
        g.set(depTrigger, 1);
        cancel = true;
        g.prefetchValue(reader.id); // Aborted: the reader's update ends unchanged.
        CHECK(g.value(reader) == 43);
        bool sawAbortedEnd = false;
        for (const auto& [attribute, changed] : rec.endNodeUpdate) {
            if (attribute == reader.id && !changed) sawAbortedEnd = true;
        }
        CHECK(sawAbortedEnd);
        cancel = false;
        rec.clear();
        CHECK(g.value(reader) == 51);
        bool sawNodeEnd = false;
        for (const auto& [attribute, status] : rec.endNodeUpdate) {
            if (attribute == reader.id && !status) sawNodeEnd = true;
        }
        CHECK(sawNodeEnd);
        bool sawCommittedValue = false;
        for (const auto& [attribute, changed] : rec.endValueUpdate) {
            if (attribute == reader.id && changed) sawCommittedValue = true;
        }
        CHECK(sawCommittedValue);
    }

    // 9. begin/endValueUpdate: an equal recompute reports no change.
    {
        Graph g;
        Recorder rec;
        rec.install(g);
        auto constant = g.rule<int>(g.root(), [](Context&) -> RuleTask { co_return 42; });
        CHECK(g.value(constant) == 42);
        rec.clear();
        g.invalidateValue(constant.id);
        CHECK(g.value(constant) == 42);
        CHECK(rec.beginValueUpdate.size() == 1);
        CHECK(rec.endValueUpdate.size() == 1 && rec.endValueUpdate[0].second == false);
    }

    // 10. begin/endSubgraphUpdate fire only when dirty flags match the pass.
    {
        Graph g;
        Recorder rec;
        rec.install(g);
        auto sg = g.makeSubgraph(g.root());
        auto source = g.input<int>(sg, 1);
        auto rule = g.rule<int>(sg, [source](Context& c) -> RuleTask {
            co_return (co_await c.read(source)) + 1;
        });
        g.setFlags(rule.id, 1);
        CHECK(g.value(rule) == 2);
        rec.clear();
        g.invalidateValue(rule.id);
        g.updateSubgraph(sg, 1);
        CHECK(rec.beginSubgraphUpdate.size() == 1 && rec.beginSubgraphUpdate[0].second == 1);
        CHECK(rec.endSubgraphUpdate.size() == 1);
        rec.clear();
        g.invalidateValue(rule.id);
        g.updateSubgraph(sg, 2); // Nothing matches flag 2: no pass, no events.
        CHECK(rec.beginSubgraphUpdate.empty() && rec.endSubgraphUpdate.empty());
    }

    // 11. begin/endGraphUpdate fire only while a graph-level update callback is
    //     installed (native graph.onUpdate).
    {
        Graph g;
        Recorder rec;
        rec.install(g);
        auto cold = g.rule<int>(g.root(), [](Context&) -> RuleTask { co_return 5; });
        g.setNeedsUpdate();
        CHECK(g.value(cold) == 5);
        CHECK(rec.beginGraphUpdate.empty()); // No update callback installed.

        // With a callback installed, the next top-level update reports the pass.
        g.defaultContext().setUpdateCallback([] {});
        auto warm = g.rule<int>(g.root(), [](Context&) -> RuleTask { co_return 6; });
        g.setNeedsUpdate();
        CHECK(g.value(warm) == 6); // First read: the update actually runs.
        CHECK(rec.beginGraphUpdate.size() == 1);
        CHECK(rec.endGraphUpdate.size() == 1);
    }

    // 12. begin/endGraphInvalidation wrap the cross-context callback; same-context
    //     invalidations emit nothing.
    {
        Graph g;
        Recorder rec;
        rec.install(g);
        auto& def = g.defaultContext();
        auto shared = g.makeSharedContext();
        auto sgInput = def.makeSubgraph();
        auto sgOutput = shared->makeSubgraph();
        auto input = g.input<int>(sgInput, 1);
        auto mid = g.rule<int>(sgOutput, [input](Context& c) -> RuleTask {
            co_return (co_await c.read(input)) + 1;
        });
        auto leaf = g.rule<int>(sgOutput, [mid](Context& c) -> RuleTask {
            co_return (co_await c.read(mid)) + 1;
        });
        shared->setInvalidationCallback([](Id) {});
        CHECK(g.value(leaf) == 3);
        rec.clear();
        g.set(input, 2);
        CHECK(g.value(leaf) == 4);
        CHECK(rec.beginGraphInvalidation.size() == 1 && rec.beginGraphInvalidation[0] == input.id);
        CHECK(rec.endGraphInvalidation.size() == 1 && rec.endGraphInvalidation[0] == input.id);
        rec.clear();
        g.invalidateValue(mid.id); // Same context: no invalidation events.
        CHECK(g.value(mid) == 3);
        CHECK(rec.beginGraphInvalidation.empty());
    }

    // 13. Profile marks, deadlines, and named events reach their slots.
    {
        Graph g;
        Recorder rec;
        rec.install(g);
        auto source = g.input<int>(g.root(), 1);
        auto event = g.registerNamedEvent("Test", "Tick");
        g.markProfile("frame");
        g.recordNamedEvent(event, source.id);
        auto past = std::chrono::steady_clock::now() - std::chrono::milliseconds(5);
        g.withDeadline(past, [&] { CHECK(g.hasDeadlinePassed()); });
        CHECK(rec.profileMark.size() == 1 && rec.profileMark[0] == "frame");
        CHECK(rec.namedEvent.size() == 1 && rec.namedEvent[0] == source.id);
        CHECK(rec.setDeadline.size() == 1);
    }

    return 0;
}
