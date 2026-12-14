#include "rules/context.h"
#include <algorithm>
#include <chrono>
#include <iomanip>
#include <iostream>
#include <vector>

using namespace atg;
using Clock = std::chrono::steady_clock;

template<class F>
double medianMs(int runs, F&& fn) {
    fn(); // warmup
    std::vector<double> times;
    times.reserve(runs);
    for (int i = 0; i < runs; ++i) {
        auto t0 = Clock::now();
        fn();
        auto t1 = Clock::now();
        times.push_back(std::chrono::duration<double, std::milli>(t1 - t0).count());
    }
    std::sort(times.begin(), times.end());
    return times[times.size() / 2];
}

int main() {
    volatile std::int64_t sink = 0;
    auto print = [](const char* name, std::size_t n, double ms) {
        std::cout << std::left << std::setw(24) << name
                  << " N=" << std::setw(10) << n
                  << std::fixed << std::setprecision(2) << std::setw(8) << ms << " ms\n";
    };

    // 1. create-inputs-rules (100,000)
    print("create-inputs-rules", 100000, medianMs(5, [&] {
        Graph g;
        auto sg = g.makeSubgraph();
        std::vector<Attribute<int>> rules;
        rules.reserve(50000);
        for (int i = 0; i < 50000; ++i) {
            auto in = g.input<int>(sg, i);
            rules.push_back(g.rule<int>(sg, [in](Context& c) -> RuleTask {
                co_return (co_await c.read(in)) + 1;
            }));
        }
        sink += static_cast<std::int64_t>(rules.size());
    }));

    // 2. fan-out (100,000)
    print("fan-out", 100000, medianMs(5, [&] {
        Graph g;
        auto sg = g.makeSubgraph();
        auto root = g.input<int>(sg, 1);
        std::vector<Attribute<int>> leaves;
        leaves.reserve(100000);
        for (int i = 0; i < 100000; ++i) {
            leaves.push_back(g.rule<int>(sg, [root, i](Context& c) -> RuleTask {
                co_return (co_await c.read(root)) + i;
            }));
        }
        for (auto& a : leaves) sink += g.value(a);
        g.set(root, 2);
        for (auto& a : leaves) sink += g.value(a);
    }));

    // 3. equal-write-cut (100,000)
    print("equal-write-cut", 100000, medianMs(5, [&] {
        Graph g;
        auto sg = g.makeSubgraph();
        auto root = g.input<int>(sg, 1);
        auto clamped = g.rule<int>(sg, [root](Context& c) -> RuleTask {
            auto v = co_await c.read(root);
            co_return v > 0 ? 1 : 0;
        });
        std::vector<Attribute<int>> leaves;
        leaves.reserve(100000);
        for (int i = 0; i < 100000; ++i) {
            leaves.push_back(g.rule<int>(sg, [clamped, i](Context& c) -> RuleTask {
                co_return (co_await c.read(clamped)) + i;
            }));
        }
        for (auto& a : leaves) sink += g.value(a);
        g.set(root, 2); // clamped stays 1 -> cut!
        for (auto& a : leaves) sink += g.value(a);
    }));

    // 4. hot-chain (100,000)
    print("hot-chain", 100000, medianMs(5, [&] {
        Graph g;
        auto sg = g.makeSubgraph();
        auto src = g.input<int>(sg, 1);
        Attribute<int> cur = src;
        for (int i = 0; i < 100000; ++i) {
            auto prev = cur;
            cur = g.rule<int>(sg, [prev](Context& c) -> RuleTask {
                co_return (co_await c.read(prev)) + 1;
            });
        }
        sink += g.value(cur);
        g.set(src, 2);
        sink += g.value(cur);
    }));

    // 5. subgraph-churn (100,000)
    print("subgraph-churn", 100000, medianMs(5, [&] {
        Graph g;
        for (int i = 0; i < 100000; ++i) {
            auto sg = g.makeSubgraph();
            auto in = g.input<int>(sg, i);
            sink += g.value(in);
            g.invalidate(sg);
        }
    }));

    // 6. hot-read-input (10,000,000)
    {
        Graph g;
        auto in = g.input<int>(g.root(), 42);
        print("hot-read-input", 10000000, medianMs(5, [&] {
            std::int64_t sum = 0;
            for (int i = 0; i < 10000000; ++i) sum += g.value(in);
            sink += sum;
        }));
    }

    // 7. hot-read-rule (10,000,000)
    {
        Graph g;
        auto in = g.input<int>(g.root(), 42);
        auto r = g.rule<int>(g.root(), [in](Context& c) -> RuleTask {
            co_return (co_await c.read(in)) * 2;
        });
        sink += g.value(r);
        print("hot-read-rule", 10000000, medianMs(5, [&] {
            std::int64_t sum = 0;
            for (int i = 0; i < 10000000; ++i) sum += g.value(r);
            sink += sum;
        }));
    }

    // 8. fan-in (100,000)
    print("fan-in", 100000, medianMs(5, [&] {
        Graph g;
        auto sg = g.makeSubgraph();
        std::vector<Attribute<int>> inputs;
        inputs.reserve(100000);
        for (int i = 0; i < 100000; ++i) inputs.push_back(g.input<int>(sg, i));
        auto sum = g.rule<int>(sg, [inputs](Context& c) -> RuleTask {
            int acc = 0;
            for (const auto& a : inputs) acc += co_await c.read(a);
            co_return acc;
        });
        sink += g.value(sum);
        g.set(inputs[0], 99);
        sink += g.value(sum);
    }));

    // 9. diamond-layers (100,000)
    print("diamond-layers", 100000, medianMs(5, [&] {
        Graph g;
        auto sg = g.makeSubgraph();
        auto a = g.input<int>(sg, 1);
        auto b = g.input<int>(sg, 2);
        for (int i = 0; i < 50000; ++i) {
            auto prevA = a, prevB = b;
            a = g.rule<int>(sg, [prevA, prevB](Context& c) -> RuleTask {
                co_return (co_await c.read(prevA)) + (co_await c.read(prevB));
            });
            b = g.rule<int>(sg, [prevA, prevB](Context& c) -> RuleTask {
                co_return (co_await c.read(prevA)) - (co_await c.read(prevB));
            });
        }
        sink += g.value(a) + g.value(b);
    }));

    // 10. cold-read-moderate (5,000)
    print("cold-read-moderate", 5000, medianMs(5, [&] {
        Graph g;
        auto sg = g.makeSubgraph();
        auto cur = g.input<int>(sg, 0);
        for (int i = 0; i < 5000; ++i) {
            auto prev = cur;
            cur = g.rule<int>(sg, [prev](Context& c) -> RuleTask {
                co_return (co_await c.read(prev)) + 1;
            });
        }
        sink += g.value(cur);
    }));

    return sink == 0 ? 0 : 0;
}
