// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  edges.cpp
//  Created by erhusoft on 2026-12-13.

#include "subgraphs/graph.h"
#include <algorithm>
#include <string>
namespace atg {
Graph::FoundInput Graph::findInput(const Node& n, Id source, bool prefetches) const {
    FoundInput result;
    const auto offset = node(source).reservation.offset();
    auto before = [&](const InputEdge& e, std::uint64_t value) { return node(e.source).reservation.offset() < value; };
    for (std::size_t run = 0; run <= n.inputRuns.size(); ++run) {
        auto begin = n.inputs.begin() + (run ? n.inputRuns[run - 1] : 0);
        auto end = run < n.inputRuns.size() ? n.inputs.begin() + n.inputRuns[run] : n.inputs.end();
        for (auto it = std::lower_bound(begin, end, offset, before);
             it != end && node(it->source).reservation.offset() == offset; ++it)
            if (it->source == source) {
                result.isInput = true;
                // What was given by hand to be there always is not what a read uses, nor is one asked for in another way.
                if (n.kind == NodeKind::direct && (it->always || it->prefetches != prefetches)) continue;
                result.index = static_cast<std::size_t>(it - n.inputs.begin());
                return result;
            }
    }
    return result;
}
std::size_t Graph::firstInput(const Node& n, Id source) const {
    const auto offset = node(source).reservation.offset();
    const auto first = std::lower_bound(n.inputs.begin(), n.inputs.end(), offset, [&](const InputEdge& e, std::uint64_t value) {
        return node(e.source).reservation.offset() < value;
    });
    return static_cast<std::size_t>(first - n.inputs.begin());
}
void Graph::settleInputs(Node& n) {
    if (n.inputRuns.empty()) return;
    auto before = [&](const InputEdge& a, const InputEdge& b) {
        return node(a.source).reservation.offset() < node(b.source).reservation.offset();
    };
    // The first run is the bulk; sort the later runs together and merge them into it once.
    auto tail = n.inputs.begin() + n.inputRuns.front();
    std::stable_sort(tail, n.inputs.end(), before);
    std::inplace_merge(n.inputs.begin(), tail, n.inputs.end(), before);
    n.inputRuns.clear();
}
void Graph::propagateMainRef(Id consumer, Id source, bool syncMainRef) {
    if (!contains(consumer) || !contains(source)) return;
    auto& n = node(consumer);
    if (n.kind != NodeKind::direct) return;
    if (!hasMainRef(source)) return;
    if (!n.valueLayout.isPOD && !n.isAsync) n.mainRef = true;
    if (syncMainRef) n.requiresMainThread = true;
}
std::size_t Graph::recordRead(Id consumer, Id source, bool read, bool always, bool reserveOutput, bool prefetches, bool syncMainRef) {
    auto& n = node(consumer); auto& s = node(source);
    if (n.kind != NodeKind::direct && !always) throw std::logic_error("Non-direct reader");
    if (consumer == source) throw std::logic_error("Cyclic edge");
    const auto consumerContext = subgraph(n.owner).context;
    if (n.kind == NodeKind::indirect) {
        // Offsets are transparent: resolve through offsets to the owning direct or mutable indirect.
        Id terminal = outputTarget(source);
        if (contains(terminal) && subgraph(node(terminal).owner).context != consumerContext)
            n.hasCrossContextInput = true;
    } else if (n.kind == NodeKind::direct) {
        Id terminal = source;
        while (contains(terminal) && node(terminal).kind != NodeKind::direct && contains(node(terminal).source))
            terminal = node(terminal).source;
        if (contains(terminal)) {
            const auto& termNode = node(terminal);
            if (subgraph(termNode.owner).context != consumerContext)
                n.hasCrossContextInput = true;
            if (termNode.mainRef) {
                if (!n.valueLayout.isPOD && !n.isAsync) n.mainRef = true;
                if (syncMainRef) n.requiresMainThread = true;
            }
        }
    }
    auto srcOffset = s.reservation.offset();
    bool externalAdd = (n.kind == NodeKind::direct && (consumer != evaluating_ || (activeUpdate_ && activeUpdate_->outsideRun)));
    // A source above the last edge extends the last run; any other starts a run. Either may already have an
    // edge, unless the inputs are a single run and the source is above all of them.
    const bool extends = n.inputs.empty() || node(n.inputs.back().source).reservation.offset() < srcOffset;
    // Every edge has its consumer among the source's outputs, so a short output list without it rules one out.
    const bool knownNew = s.outputs.size() <= 16 && std::find(s.outputs.begin(), s.outputs.end(), consumer) == s.outputs.end();
    bool isInput = false;
    if (!knownNew && (!extends || !n.inputRuns.empty())) {
        const auto found = findInput(n, source, prefetches);
        isInput = found.isInput;
        // One that is given by hand is always one more.
        const bool byHand = n.kind == NodeKind::direct && !read;
        if (!byHand && found.index != std::string::npos) {
            n.inputs[found.index].read |= read;
            return found.index;
        }
    }
    if (n.kind == NodeKind::direct && n.inputs.size() == n.inputCapacity) {
        n.inputCapacity = n.inputCapacity ? n.inputCapacity * 2 : 2;
        subgraph(n.owner).zone.reallocate(n.inputBlock, n.inputCapacity * 5, 1);
    }
    const auto target = reserveOutput ? outputTarget(source) : Id{};
    if (target) registerOutput(target, consumer, source);
    InputEdge edge{source, s.version, read, externalAdd ? n.dirty : true, always, prefetches, target};
    // What changed before is no news for the new reader, so the next change is to be compared again.
    if (s.projection) s.projection->hasChanged = false;
    auto index = n.inputs.size();
    if (isInput) {
        // Of those with the same source, the last one goes first.
        settleInputs(n);
        index = firstInput(n, source);
        n.inputs.insert(n.inputs.begin() + static_cast<std::ptrdiff_t>(index), edge);
    } else {
        n.inputs.push_back(edge); s.outputs.push_back(consumer);
        if (!extends) {
            n.inputRuns.push_back(static_cast<std::uint32_t>(index));
            if (n.inputRuns.size() > kMaxInputRuns) { settleInputs(n); index = firstInput(n, source); }
        }
    }
    s.hasOffsetReaders |= n.kind == NodeKind::offset;
    s.hasUnprefetchedReaders |= !prefetches;
    if (!traces_.empty() && n.kind == NodeKind::direct) emitTrace(TraceEventKind::addEdge, consumer, source);
    if (traceTable_ && traceTable_->nodeAddEdge) {
        std::uint8_t options = 0;
        if (!prefetches) options |= traceInputUnprefetched;
        if (always) options |= traceInputAlwaysEnabled;
        traceTable_->nodeAddEdge(consumer, source, options);
        // A fresh edge starts pending when its changed bit starts set (explicit edges
        // on dirty readers and every body-created edge).
        const bool freshPending = externalAdd ? n.dirty : true;
        if (freshPending && traceTable_->nodeSetEdgePending) traceTable_->nodeSetEdgePending(consumer, source, true);
    }
    return index;
}
std::vector<Id> Graph::inputs(Id id) const {
    auto& n = node(id);
    std::vector<InputEdge> edges(n.inputs);
    if (!n.inputRuns.empty())
        std::stable_sort(edges.begin(), edges.end(), [&](const InputEdge& a, const InputEdge& b) {
            return node(a.source).reservation.offset() < node(b.source).reservation.offset();
        });
    std::vector<Id> result;
    for (auto& e : edges) result.push_back(e.source);
    return result;
}
}
