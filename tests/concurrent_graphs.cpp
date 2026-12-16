#include "subgraphs/graph.h"
#include "tests/check.h"
#include <set>
#include <thread>
#include <vector>
// Independent graphs may be created, used and destroyed on different threads: the only state they
// share is the page pool and the identity counters.
int main() {
    constexpr int threads = 8, rounds = 100, nodes = 64;
    std::vector<std::vector<std::uint16_t>> tags(threads);
    std::vector<std::thread> workers;
    for (int t = 0; t < threads; ++t) {
        workers.emplace_back([&, t] {
            for (int r = 0; r < rounds; ++r) {
                atg::Graph g;
                auto root = g.root();
                auto first = g.input<int>(root, r);
                tags[t].push_back(first.id.graph());
                for (int n = 1; n < nodes; ++n) CHECK(g.value(g.input<int>(root, n)) == n);
                CHECK(g.value(first) == r);
            }
        });
    }
    for (auto& w : workers) w.join();
    std::set<std::uint16_t> unique;
    for (auto& list : tags) unique.insert(list.begin(), list.end());
    CHECK(unique.size() == static_cast<std::size_t>(threads * rounds));
    return 0;
}
