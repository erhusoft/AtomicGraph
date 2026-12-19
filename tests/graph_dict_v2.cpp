#include "rules/context.h"
#include "tests/check.h"
#include <string>

// Native graph/dict v2 format: the debug server's JSON description matches
// the AGGraphDescription "graph/dict" format (version 2).
int main() {
    atg::Graph g;
    auto root = g.root();

    // 1. Empty graph: verify graph/dict v2 structure and key names.
    {
        auto json = g.graphDictDescription();
        CHECK(json.find("\"version\":2") != std::string::npos);
        CHECK(json.find("\"counters\":") != std::string::npos);
        CHECK(json.find("\"graphs\":[") != std::string::npos);
        CHECK(json.find("\"types\":[]") != std::string::npos);
        CHECK(json.find("\"transaction_count\":") != std::string::npos);
    }

    // 2. Graph with a subgraph and an input+rule+edge.
    {
        auto sg = g.makeSubgraph(root);
        auto input = g.input<int>(sg, 42);
        auto rule = g.rule<int>(sg, [input](atg::Context& c) -> atg::RuleTask {
            co_return (co_await c.read(input)) + 1;
        });
        CHECK(g.value(rule) == 43);

        auto json = g.graphDictDescription();
        CHECK(json.find("\"nodes\":") != std::string::npos);
        CHECK(json.find("\"edges\":[{") != std::string::npos);
        CHECK(json.find("\"src\":") != std::string::npos);
        CHECK(json.find("\"dst\":") != std::string::npos);
        CHECK(json.find("\"desc\":") != std::string::npos);
        CHECK(json.find("\"context_id\":") != std::string::npos);

        auto jsonValues = g.graphDictDescription(true);
        CHECK(jsonValues.find("\"value\":") != std::string::npos);
    }

    // 3. Subgraph parent-child relationship.
    {
        (void)g.makeSubgraph(root);
        auto json = g.graphDictDescription();
        CHECK(json.find("\"children\":") != std::string::npos);
    }

    return 0;
}
