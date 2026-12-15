// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  verify.cpp
//  Created by erhusoft on 2026-12-13.

#include "subgraphs/graph.h"
#include <algorithm>
#include <stdexcept>
#include <string>
namespace atg {
void Graph::verify() const {
    if (invalidated_) throw std::logic_error("Graph::verify failed: graph is invalidated");

    std::size_t countedLiveNodes = 0;
    std::size_t countedIndirectNodes = 0;

    for (std::uint32_t i = 0; i < nodes_.size(); ++i) {
        if (!nodes_.isLiveIndex(i)) continue;
        const auto& n = nodes_.at(i);
        ++countedLiveNodes;
        if (n.kind != NodeKind::direct) ++countedIndirectNodes;

        if (!isLive(n.owner)) {
            throw std::logic_error("Graph::verify failed: node #" + std::to_string(i) + " has dead owner");
        }
        const auto& sg = subgraph(n.owner);
        if (std::find(sg.members.begin(), sg.members.end(), n.id) == sg.members.end()) {
            throw std::logic_error("Graph::verify failed: node #" + std::to_string(i) + " missing from owner.members");
        }
        for (const auto& edge : n.inputs) {
            if (!contains(edge.source)) {
                throw std::logic_error("Graph::verify failed: node #" + std::to_string(i) + " has dead input");
            }
            const auto& src = node(edge.source);
            if (std::find(src.outputs.begin(), src.outputs.end(), n.id) == src.outputs.end()) {
                throw std::logic_error("Graph::verify failed: asymmetric input edge on node #" + std::to_string(i));
            }
        }
        for (auto outId : n.outputs) {
            if (!contains(outId)) {
                throw std::logic_error("Graph::verify failed: node #" + std::to_string(i) + " has dead output");
            }
            const auto& consumer = node(outId);
            auto it = std::find_if(consumer.inputs.begin(), consumer.inputs.end(),
                                   [&](const InputEdge& e) { return e.source == n.id; });
            if (it == consumer.inputs.end()) {
                throw std::logic_error("Graph::verify failed: asymmetric output edge on node #" + std::to_string(i));
            }
        }
    }

    if (countedLiveNodes != nodeCount_) {
        throw std::logic_error("Graph::verify failed: nodeCount mismatch");
    }
    if (countedIndirectNodes != liveIndirectNodes_) {
        throw std::logic_error("Graph::verify failed: liveIndirectNodes mismatch");
    }

    std::size_t countedSubgraphs = 0;
    for (const auto& slot : subgraphs_) {
        if (!slot.object) continue;
        const auto& sg = *slot.object;
        if (sg.id != root_) ++countedSubgraphs;
        for (auto [childId, tag] : sg.children) {
            (void)tag;
            if (!isLive(childId)) {
                throw std::logic_error("Graph::verify failed: subgraph #" + std::to_string(sg.id.index()) + " has dead child");
            }
            const auto& child = subgraph(childId);
            if (std::find(child.parents.begin(), child.parents.end(), sg.id) == child.parents.end()) {
                throw std::logic_error("Graph::verify failed: asymmetric subgraph child/parent link");
            }
        }
        for (auto parentId : sg.parents) {
            if (!isLive(parentId)) {
                throw std::logic_error("Graph::verify failed: subgraph #" + std::to_string(sg.id.index()) + " has dead parent");
            }
            const auto& parent = subgraph(parentId);
            auto it = std::find_if(parent.children.begin(), parent.children.end(),
                                   [&](const auto& entry) { return entry.first == sg.id; });
            if (it == parent.children.end()) {
                throw std::logic_error("Graph::verify failed: asymmetric subgraph parent/child link");
            }
        }
    }

    if (countedSubgraphs != liveSubgraphs_) {
        throw std::logic_error("Graph::verify failed: liveSubgraphs mismatch");
    }
}
}
