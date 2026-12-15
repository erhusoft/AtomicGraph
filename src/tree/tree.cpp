// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  tree.cpp
//  Created by erhusoft on 2026-12-13.

#include "subgraphs/graph.h"
#include <stdexcept>
namespace atg {
TreeElementId Graph::beginTreeElement(Id sgId, Id value, std::string typeName, std::uint32_t flags) {
    auto& sg = subgraph(sgId);
    if (sg.falling) throw std::logic_error("Cannot record tree element in falling subgraph");
    TreeElementId id = nextTreeElementId_++;
    TreeElementId parent = sg.treeStack.empty() ? 0 : sg.treeStack.back();
    TreeElement elem;
    elem.id = id;
    elem.subgraph = sgId;
    elem.parent = parent;
    elem.value = value;
    elem.flags = flags;
    elem.typeName = std::move(typeName);
    treeElements_.emplace(id, std::move(elem));
    sg.treeElements.push_back(id);
    if (parent) {
        treeElements_.at(parent).children.push_back(id);
    } else if (!sg.treeRoot) {
        sg.treeRoot = id;
    }
    sg.treeStack.push_back(id);
    return id;
}

void Graph::endTreeElement(Id sgId) {
    auto& sg = subgraph(sgId);
    if (sg.treeStack.empty()) throw std::logic_error("Unbalanced endTreeElement");
    sg.treeStack.pop_back();
}

void Graph::addTreeValue(Id sgId, std::string key, Id attribute, std::string typeName, std::uint32_t flags) {
    auto& sg = subgraph(sgId);
    TreeElementId target = !sg.treeStack.empty() ? sg.treeStack.back() : sg.treeRoot;
    if (!target) throw std::logic_error("No active or root tree element in subgraph");
    treeElements_.at(target).values.push_back(TreeValue{std::move(key), attribute, std::move(typeName), flags});
}

TreeElementId Graph::treeRoot(Id sgId) const {
    return subgraph(sgId).treeRoot;
}

const TreeElement& Graph::treeElement(TreeElementId id) const {
    auto it = treeElements_.find(id);
    if (it == treeElements_.end()) throw std::invalid_argument("Unknown TreeElementId");
    return it->second;
}

void Graph::visitTree(Id sgId, const std::function<void(const TreeElement&, std::size_t)>& visitor) const {
    auto rootId = treeRoot(sgId);
    if (!rootId) return;
    struct Frame { TreeElementId id; std::size_t depth; };
    std::vector<Frame> stack{{rootId, 0}};
    while (!stack.empty()) {
        auto [id, depth] = stack.back();
        stack.pop_back();
        auto it = treeElements_.find(id);
        if (it == treeElements_.end()) continue;
        const auto& elem = it->second;
        visitor(elem, depth);
        for (auto ri = elem.children.rbegin(); ri != elem.children.rend(); ++ri) {
            stack.push_back({*ri, depth + 1});
        }
    }
}

void Graph::clearSubgraphTree(Id sgId) {
    if (!isLive(sgId)) return;
    auto& sg = subgraph(sgId);
    for (auto id : sg.treeElements) treeElements_.erase(id);
    sg.treeElements.clear();
    sg.treeStack.clear();
    sg.treeRoot = 0;
}
}
