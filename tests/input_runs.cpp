#include "rules/context.h"
#include "tests/check.h"
#include <algorithm>
#include <vector>
// Inputs read out of address order are kept in sorted runs and merged when the rule finishes.
namespace {
bool sortedByAddress(atg::Graph& g, atg::Id id) {
    auto inputs = g.inputs(id);
    for (std::size_t i = 1; i < inputs.size(); ++i)
        if (g.reservation(inputs[i - 1]).offset() >= g.reservation(inputs[i]).offset()) return false;
    return true;
}
}
int main() {
    atg::Graph g;
    auto root = g.root();
    std::vector<atg::Attribute<int>> inputs;
    for (int i = 0; i < 300; ++i) inputs.push_back(g.input<int>(root, i));
    // Descending reads open a run per read, far past any run limit; each source is read twice.
    int changedSeen = 0;
    auto descending = g.rule<int>(root, [&](atg::Context& c) -> atg::RuleTask {
        int sum = 0;
        for (auto i = inputs.size(); i > 0; --i) sum += co_await c.read(inputs[i - 1]);
        for (int i = 300; i > 0; i -= 7) sum += co_await c.read(inputs[i - 1]);
        if (c.anyInputsChanged()) ++changedSeen;
        co_return sum;
    });
    int expected = 0;
    for (int i = 0; i < 300; ++i) expected += i;
    int twice = 0;
    for (int i = 300; i > 0; i -= 7) twice += i - 1;
    CHECK(g.value(descending) == expected + twice);
    CHECK(g.inputs(descending.id).size() == 300);
    CHECK(sortedByAddress(g, descending.id));
    g.verify();
    g.set(inputs[150], 1000);
    CHECK(g.value(descending) == expected + twice - 150 + 1000);
    CHECK(g.inputs(descending.id).size() == 300 && sortedByAddress(g, descending.id));
    CHECK(changedSeen == 2);
    g.verify();
    // Interleaved reads: two rising sequences woven together, and a source dropped on the next run.
    bool skip = false;
    auto interleaved = g.rule<int>(root, [&](atg::Context& c) -> atg::RuleTask {
        int sum = 0;
        for (int i = 0; i < 150; ++i) {
            sum += co_await c.read(inputs[150 + i]);
            if (!(skip && i == 10)) sum += co_await c.read(inputs[i]);
        }
        co_return sum;
    });
    g.set(inputs[150], 150);
    CHECK(g.value(interleaved) == expected);
    CHECK(g.inputs(interleaved.id).size() == 300 && sortedByAddress(g, interleaved.id));
    skip = true; g.set(inputs[0], 0); g.set(inputs[1], 1);
    // Unchanged inputs: the rule does not run again, so force it through a changed input.
    g.set(inputs[2], 5);
    CHECK(g.value(interleaved) == expected + 3 - 10);
    auto after = g.inputs(interleaved.id);
    CHECK(after.size() == 299 && sortedByAddress(g, interleaved.id));
    CHECK(std::find(after.begin(), after.end(), inputs[10].id) == after.end());
    g.verify();
}
