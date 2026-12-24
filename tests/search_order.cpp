// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  search_order.cpp
//
// In which order a search visits attributes when there are offsets and indirects in between, and when readers go.
#include "rules/context.h"
#include "tests/check.h"
#include <map>
#include <string>
#include <vector>

using namespace atg;

namespace {
struct Pair {
    int x, y;
    bool operator==(const Pair&) const = default;
};
struct Fixture {
    Graph g;
    std::map<std::uint64_t, std::string> names;

    template<class T> Attribute<T> named(const std::string& name, Attribute<T> a) { names[a.id.raw()] = name; return a; }
    Attribute<int> input(const std::string& name, int v) { return named(name, g.input<int>(g.root(), v)); }
    /// A rule that reads some attributes in their order, and has run.
    Attribute<int> reader(const std::string& name, std::vector<Attribute<int>> of, Id owner = {}) {
        const auto r = named(name, g.rule<int>(owner ? owner : g.root(), [of](Context& c) -> RuleTask {
            int sum = 0;
            for (const auto a : of) sum += co_await c.read(a);
            co_return sum;
        }));
        g.value(r);
        return r;
    }
    std::string search(Id from, std::uint32_t options) {
        std::string seen;
        g.breadthFirstSearch(from, options, [&](Id id) { seen += names.count(id.raw()) ? names[id.raw()] : "?"; return false; });
        return seen;
    }
};

void throughOffsets() {
    Fixture f;
    const auto p = f.named("p", f.g.input<Pair>(f.g.root(), Pair{1, 2}));
    const auto x = f.named("x", f.g.offset<Pair, int>(f.g.root(), p, offsetof(Pair, x)));
    const auto y = f.named("y", f.g.offset<Pair, int>(f.g.root(), p, offsetof(Pair, y)));
    CHECK(f.search(p.id, searchOutputs) == "p");
    f.reader("a", {y});
    const auto b = f.reader("b", {x});
    f.reader("c", {y, x});
    // Whoever reads a part reads the whole, in the order in which they came.
    CHECK(f.search(p.id, searchOutputs) == "pabc");
    CHECK(f.search(y.id, searchOutputs) == "pabc");
    CHECK(f.search(x.id, 0) == "p");
    CHECK(f.search(b.id, searchInputs) == "bp");
}

void throughIndirects() {
    Fixture f;
    const auto a = f.input("a", 1), b = f.input("b", 2);
    const auto i = f.named("i", f.g.indirect<int>(f.g.root(), a)), j = f.named("j", f.g.indirect<int>(f.g.root(), i));
    const auto r = f.reader("r", {j}), s = f.reader("s", {i}), t = f.reader("t", {i, b});
    // It takes a turn: what is behind it comes later.
    CHECK(f.search(t.id, searchInputs) == "tba");
    CHECK(f.search(r.id, searchInputs) == "ra");
    CHECK(f.search(a.id, searchOutputs) == "astr");
    // Its readers are its own.
    CHECK(f.search(i.id, searchOutputs) == "str");
    CHECK(f.search(j.id, searchOutputs) == "r");
    CHECK(f.search(i.id, searchInputs) == "a");
    CHECK(f.search(i.id, 0).empty());
    f.reader("u", {a});
    f.g.setSource(i.id, b.id);
    CHECK(f.search(a.id, searchOutputs) == "au");
    CHECK(f.search(b.id, searchOutputs) == "btsr");
    CHECK(f.search(s.id, searchInputs) == "sb");
}

void throughOtherGraphs() {
    Fixture f;
    auto shared = f.g.makeSharedContext();
    const auto other = shared->makeSubgraph();
    const auto p = f.named("p", f.g.input<Pair>(f.g.root(), Pair{1, 2}));
    const auto x = f.named("x", f.g.offset<Pair, int>(other, p, offsetof(Pair, x)));
    f.reader("a", {x}, other);
    f.reader("b", {x});
    // The graph of who reads a part counts, and not the one of the part.
    CHECK(f.search(p.id, searchOutputs) == "pb");
    CHECK(f.search(p.id, searchOutputs | traverseGraphContexts) == "pab");
}

void afterReadersGo() {
    Fixture f;
    const auto a = f.input("a", 1);
    const auto s = f.g.makeSubgraph(f.g.root());
    f.reader("1", {a}, s);
    for (const auto name : {"2", "3", "4"}) f.reader(name, {a});
    CHECK(f.search(a.id, searchOutputs) == "a1234");
    // The last one takes the place of the one that goes.
    f.g.invalidate(s);
    CHECK(f.search(a.id, searchOutputs) == "a423");
    f.reader("5", {a});
    CHECK(f.search(a.id, searchOutputs) == "a4235");
}
}

int main() {
    throughOffsets();
    throughIndirects();
    throughOtherGraphs();
    afterReadersGo();
}
