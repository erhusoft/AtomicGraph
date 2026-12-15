// SPDX-License-Identifier: Apache-2.0
#include "rules/context.h"
#include <algorithm>
#include <charconv>
#include <iostream>
#include <string_view>

int main(int argc, char** argv) {
    if (argc != 4) return 2;
    const std::string_view mode = argv[1], shape = argv[2], depthText = argv[3];
    int depth = 0;
    auto parsed = std::from_chars(depthText.data(), depthText.data() + depthText.size(), depth);
    if ((mode != "recursive" && mode != "iterative") ||
        (shape != "chain" && shape != "diamond") ||
        parsed.ec != std::errc{} || parsed.ptr != depthText.data() + depthText.size() || depth <= 0)
        return 2;

    atg::Graph graph;
    const auto root = graph.root();
    auto head = graph.input<int>(root, 0);
    auto left = head, right = head;
    int completed = 0, activeReads = 0, maxNestedReads = 0;
    auto makeNode = [&](atg::Attribute<int> source, std::optional<atg::Attribute<int>> other) {
        return graph.rule<int>(root, [&, source, other](atg::Context& c) -> atg::RuleTask {
            int first, result;
            if (mode == "recursive") {
                // Test-only synchronous reads deliberately nest Graph::value updates.
                // The normal native rule API uses co_await instead.
                auto read = [&](atg::Attribute<int> attr) {
                    struct ReadGuard {
                        int& count;
                        ~ReadGuard() { --count; }
                    };
                    ++activeReads;
                    maxNestedReads = std::max(maxNestedReads, activeReads);
                    ReadGuard guard{activeReads};
                    int value = graph.withoutUpdate([&] { return graph.value(attr); });
                    graph.recordDynamicRead(c.attribute(), attr.id);
                    return value;
                };
                first = read(source);
                result = other ? (first + read(*other)) / 2 : first;
            } else {
                first = co_await c.read(source);
                result = other ? (first + (co_await c.read(*other))) / 2 : first;
            }
            ++completed;
            co_return result + 1;
        });
    };
    for (int i = 0; i < depth; ++i) {
        auto oldLeft = left, oldRight = right;
        left = makeNode(oldLeft, shape == "diamond" ? std::optional{oldRight} : std::nullopt);
        right = shape == "diamond" ? makeNode(oldLeft, oldRight) : left;
    }
    const int initial = graph.value(left);
    graph.set(head, 42);
    const int updated = graph.value(left);
    const int beforeEqualWrite = completed;
    graph.set(head, 42);
    const int repeated = graph.value(left);
    const int expectedNodes = shape == "diamond" ? 2 * depth - 1 : depth;
    if (initial != depth || updated != depth + 42 || repeated != updated ||
        completed != beforeEqualWrite || completed != 2 * expectedNodes) {
        std::cerr << "Verification failed initial=" << initial << " updated=" << updated
                  << " repeated=" << repeated << " completed=" << completed
                  << " expectedCompleted=" << 2 * expectedNodes << '\n';
        return 1;
    }
    std::cout << "OK initial=" << initial << " updated=" << updated
              << " completed=" << completed << " maxNestedReads=" << maxNestedReads << " maxUpdateDepth=" << graph.maxUpdateDepth() << '\n';
}
