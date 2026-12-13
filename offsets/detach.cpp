#include "subgraphs/graph.h"
#include <algorithm>
#include <unordered_set>
namespace atg {
void Graph::detachOffsetReaders(Id id) {
    std::vector<Id> stack{id}; std::unordered_set<std::uint64_t> seen;
    while (!stack.empty()) {
        auto offset = stack.back(); stack.pop_back();
        if (!seen.insert(offset.raw()).second) continue;
        auto readers = node(offset).outputs;
        for (auto reader : readers) {
            auto& n = node(reader);
            if (n.kind == NodeKind::offset) { stack.push_back(reader); continue; }
            if (n.kind == NodeKind::indirect) continue;
            for (auto& e : n.inputs) if (e.source == offset) releaseOutput(e);
            std::erase_if(n.inputs, [&](auto& e) { return e.source == offset; });
            std::erase(node(offset).outputs, reader);
            parkIfUnreferenced(offset);
        }
    }
}
}
