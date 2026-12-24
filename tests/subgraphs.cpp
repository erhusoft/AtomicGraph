#include "subgraphs/graph.h"
#include "tests/check.h"
// Exercises subgraph identity, DAG edges, and child enumeration.
int main() {
    atg::Graph g;
    auto root = g.root();
    auto sub = g.makeSubgraph(root);
    auto a = g.input<int>(sub, 41);
    auto b = g.input<std::string>(root, "hello");
    CHECK(g.stored(a) == 41 && g.stored(b) == "hello");
    CHECK(g.owner(a.id) == sub);
    CHECK(g.nodeCount() == 2);
    CHECK(g.reservation(a.id).start == 24);
    CHECK(g.valueReservation(a.id).start == 52);
    auto body = g.input<int>(sub, 7, {128, 8});
    CHECK(g.reservation(body.id).size == 160);
    g.setBody(body.id, std::string("state"));
    CHECK(std::any_cast<std::string>(g.body(body.id)) == "state");
    CHECK(!g.body(g.input(g.root(), 1).id).has_value());
    g.addInput(body.id, a.id);
    g.addInput(body.id, a.id);
    // Each one that is given by hand is an input of its own.
    CHECK((g.inputs(body.id) == std::vector<atg::Id>{a.id, a.id}));
    CHECK(g.outputs(a.id) == std::vector<atg::Id>{body.id});
    CHECK(g.inputBlock(body.id).size == 10);
    CHECK(g.outputBlock(a.id).size == 8);
    auto third = g.input<int>(sub, 3);
    auto fourth = g.input<int>(sub, 4);
    g.addInput(body.id, third.id);
    g.addInput(body.id, fourth.id);
    CHECK(g.inputBlock(body.id).size == 20);
    auto other = g.makeSubgraph(root);
    auto child = g.makeSubgraph(sub);
    g.addChild(other, child, 7);
    CHECK(g.children(other).at(0).second == 3);
    rejects([&] { g.addChild(child, root); });
    g.removeChild(other, child);
    CHECK(g.children(other).empty());
    auto s1 = g.makeSubgraph(other), s2 = g.makeSubgraph(other), s3 = g.makeSubgraph(other);
    g.removeChild(other, s1);
    CHECK(g.children(other).at(0).first == s3);
    CHECK(g.children(other).at(1).first == s2);
    atg::Graph foreign;
    rejects([&] { g.addInput(a.id, foreign.input<int>(foreign.root(), 0).id); });
    rejects([&] { g.addInput(a.id, a.id); });
}
