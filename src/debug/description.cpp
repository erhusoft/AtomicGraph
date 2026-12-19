// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  description.cpp
//  Created by erhusoft on 2026-12-13.

#include "subgraphs/graph.h"
#include <fstream>
#include <sstream>
namespace atg {
namespace {
const char* kindName(NodeKind k) {
    switch (k) {
    case NodeKind::direct: return "direct";
    case NodeKind::offset: return "offset";
    case NodeKind::indirect: return "indirect";
    }
    return "unknown";
}
}

std::vector<Id> Graph::findAttributes(const SearchOptions& options) const {
    if (invalidated_) throw std::logic_error("Graph invalidated");
    std::vector<Id> result;
    for (std::uint32_t i = 0; i < nodes_.size(); ++i) {
        if (!nodes_.isLiveIndex(i)) continue;
        const auto& n = nodes_.at(i);
        if (options.subgraph && n.owner != options.subgraph) continue;
        if (options.flagsMask && (n.flags & options.flagsMask) == 0) continue;
        if (options.onlyDirty && !n.dirty) continue;
        if (options.onlyWithValue && !n.value.has_value()) continue;
        if (options.kind && n.kind != *options.kind) continue;
        result.push_back(n.id);
    }
    return result;
}

namespace {
// Serializes a stored value for description output. Known scalars print their
// value; other types report their kind because bodies are not inspected. The
// truncation limit applies to the value's own text before any decoration.
std::string serializeDescriptionValue(const std::any& value, std::size_t limit,
                                     const std::function<std::string(const std::any&)>* hook) {
    std::string text;
    bool quote = false;
    if (auto v = std::any_cast<int>(&value)) text = std::to_string(*v);
    else if (auto v = std::any_cast<unsigned>(&value)) text = std::to_string(*v);
    else if (auto v = std::any_cast<long long>(&value)) text = std::to_string(*v);
    else if (auto v = std::any_cast<std::uint64_t>(&value)) text = std::to_string(*v);
    else if (auto v = std::any_cast<std::int64_t>(&value)) text = std::to_string(*v);
    else if (auto v = std::any_cast<bool>(&value)) text = *v ? "true" : "false";
    else if (auto v = std::any_cast<double>(&value)) text = std::to_string(*v);
    else if (auto v = std::any_cast<float>(&value)) text = std::to_string(*v);
    else if (auto v = std::any_cast<std::string>(&value)) { text = *v; quote = true; }
    else if (hook != nullptr && *hook != nullptr) {
        text = (*hook)(value);
        if (text.empty()) text = "<" + std::string(value.type().name()) + ">";
    } else text = "<" + std::string(value.type().name()) + ">";
    if (limit != 0 && text.size() > limit) text.resize(limit);
    return quote ? '"' + text + '"' : text;
}
}

std::string Graph::description() const {
    return description(DescriptionOptions{});
}

std::string Graph::description(const DescriptionOptions& options) const {
    if (invalidated_) return "Graph(invalidated)";
    std::ostringstream out;
    out << "Graph(id=" << graphCounterID_
        << ", nodes=" << (nodeCount_ - liveIndirectNodes_)
        << ", totalNodes=" << nodeCount_
        << ", subgraphs=" << liveSubgraphs_
        << ", transactions=" << transactionCount_
        << ", updates=" << updateCount_
        << ", changes=" << changeCount_ << ")\n";
    const std::function<std::string(const std::any&)> hook = descriptionValueFormatter_;
    for (const auto& slot : subgraphs_) {
        if (!slot.object) continue;
        const auto& sg = *slot.object;
        out << "  Subgraph#" << sg.id.index()
            << " (context=" << sg.context
            << ", members=" << sg.members.size()
            << ", children=" << sg.children.size() << ")\n";
        for (auto member : sg.members) {
            if (!contains(member)) continue;
            const auto& n = node(member);
            out << "    Node#" << n.id.index()
                << " [" << kindName(n.kind)
                << (n.evaluate ? ", rule" : ", input")
                << (n.dirty ? ", dirty" : "")
                << (n.value.has_value() ? ", hasValue" : "")
                << ", v=" << n.version
                << ", flags=" << static_cast<unsigned>(n.flags)
                << ", in=" << n.inputs.size()
                << ", out=" << n.outputs.size();
            if (options.includeValues && n.value.has_value()) {
                out << ", value=" << serializeDescriptionValue(n.value, options.truncationLimit, &hook);
            }
            out << "]\n";
        }
    }
    return out.str();
}

std::string Graph::dotDescription() const {
    if (invalidated_) return "digraph AtomicGraph {}\n";
    std::ostringstream out;
    out << "digraph AtomicGraph {\n";
    for (const auto& slot : subgraphs_) {
        if (!slot.object) continue;
        const auto& sg = *slot.object;
        out << "  subgraph cluster_sg_" << sg.id.index() << " {\n";
        out << "    label=\"Subgraph #" << sg.id.index() << " (ctx=" << sg.context << ")\";\n";
        for (auto member : sg.members) {
            if (!contains(member)) continue;
            const auto& n = node(member);
            out << "    n_" << n.id.index()
                << " [label=\"#" << n.id.index() << " " << kindName(n.kind)
                << " v" << n.version << (n.dirty ? "*" : "") << "\"];\n";
        }
        out << "  }\n";
    }
    for (std::uint32_t i = 0; i < nodes_.size(); ++i) {
        if (!nodes_.isLiveIndex(i)) continue;
        const auto& n = nodes_.at(i);
        for (auto target : n.outputs) {
            if (contains(target))
                out << "  n_" << n.id.index() << " -> n_" << target.index() << ";\n";
        }
    }
    out << "}\n";
    return out.str();
}

std::string Graph::jsonDescription() const {
    if (invalidated_) return "{\"invalidated\":true}";
    std::ostringstream out;
    out << "{"
        << "\"graphID\":" << graphCounterID_
        << ",\"nodes\":" << (nodeCount_ - liveIndirectNodes_)
        << ",\"totalNodes\":" << nodeCount_
        << ",\"subgraphs\":" << liveSubgraphs_
        << ",\"transactions\":" << transactionCount_
        << ",\"updates\":" << updateCount_
        << ",\"changes\":" << changeCount_
        << ",\"subgraphList\":[";
    bool firstSg = true;
    for (const auto& slot : subgraphs_) {
        if (!slot.object) continue;
        const auto& sg = *slot.object;
        if (!firstSg) out << ',';
        firstSg = false;
        out << "{\"id\":" << sg.id.index()
            << ",\"context\":" << sg.context
            << ",\"memberCount\":" << sg.members.size() << "}";
    }
    out << "],\"nodeList\":[";
    bool firstNode = true;
    for (std::uint32_t i = 0; i < nodes_.size(); ++i) {
        if (!nodes_.isLiveIndex(i)) continue;
        const auto& n = nodes_.at(i);
        if (!firstNode) out << ',';
        firstNode = false;
        out << "{\"id\":" << n.id.index()
            << ",\"owner\":" << n.owner.index()
            << ",\"kind\":\"" << kindName(n.kind) << "\""
            << ",\"isRule\":" << (n.evaluate ? "true" : "false")
            << ",\"dirty\":" << (n.dirty ? "true" : "false")
            << ",\"hasValue\":" << (n.value.has_value() ? "true" : "false")
            << ",\"version\":" << n.version
            << ",\"flags\":" << static_cast<unsigned>(n.flags)
            << ",\"outputs\":[";
        for (std::size_t j = 0; j < n.outputs.size(); ++j) {
            if (j) out << ',';
            out << n.outputs[j].index();
        }
        out << "]}";
    }
    out << "]}";
    return out.str();
}

bool Graph::archiveJSON(const std::string& path) const {
    auto json = jsonDescription();
    std::ofstream out(path, std::ios::out | std::ios::trunc);
    if (!out.is_open()) return false;
    out << json << '\n';
    return out.good();
}
}
