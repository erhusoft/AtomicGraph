// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  verify.cpp
//  Created by erhusoft on 2026-12-13.

#include "subgraphs/graph.h"
#include <algorithm>
#include <unordered_map>
#include <utility>
#include <vector>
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

    // Every live edge that reserved a propagation slot owns exactly one slot on its terminal producer.
    using Slot = std::pair<std::uint64_t, std::uint64_t>;
    std::unordered_map<std::uint64_t, std::vector<Slot>> expectedSlots;
    for (std::uint32_t i = 0; i < nodes_.size(); ++i) {
        if (!nodes_.isLiveIndex(i)) continue;
        const auto& n = nodes_.at(i);
        for (const auto& edge : n.inputs)
            if (contains(edge.outputTarget))
                expectedSlots[edge.outputTarget.raw()].emplace_back(n.id.raw(), edge.source.raw());
    }
    for (std::uint32_t i = 0; i < nodes_.size(); ++i) {
        if (!nodes_.isLiveIndex(i)) continue;
        const auto& n = nodes_.at(i);
        std::vector<Slot> slots;
        slots.reserve(n.terminalOutputs.size());
        for (const auto& slot : n.terminalOutputs) slots.emplace_back(slot.reader.raw(), slot.input.raw());
        auto expected = expectedSlots[n.id.raw()];
        std::sort(slots.begin(), slots.end());
        std::sort(expected.begin(), expected.end());
        if (slots != expected) {
            throw std::logic_error("Graph::verify failed: node #" + std::to_string(i) + " has stale or missing output slots");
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
