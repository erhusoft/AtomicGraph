#include "subgraphs/graph.h"
namespace atg {
void Graph::invalidateValue(Id id) {
    auto& n = node(id); n.dirty = true; n.force = true; n.selfModified = false;
    markDirtyFlags(n.owner, n.flags); propagate(id);
}
void Graph::invalidateAllValues() {
    for (std::uint32_t i = 0; i < nodes_.size(); ++i) {
        if (nodes_.isLiveIndex(i) && nodes_.at(i).evaluate) {
            auto& n = nodes_.at(i);
            n.dirty = true; n.force = true; n.selfModified = false;
            markDirtyFlags(n.owner, n.flags);
        }
    }
}
}
