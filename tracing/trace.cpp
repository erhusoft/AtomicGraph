#include "subgraphs/graph.h"
#include <algorithm>
namespace atg {
TraceId Graph::addTrace(std::function<void(const TraceEvent&)> callback) {
    if (invalidated_) throw std::logic_error("Graph invalidated");
    auto id = nextTraceId_++;
    traces_.emplace_back(id, std::move(callback));
    return id;
}

void Graph::removeTrace(TraceId id) {
    std::erase_if(traces_, [&](const auto& entry) { return entry.first == id; });
}

void Graph::recordNamedEvent(std::string name, Id subject) {
    if (traces_.empty()) return;
    emitTrace(TraceEventKind::namedEvent, subject, {}, false, std::move(name));
}

void Graph::emitTrace(TraceEventKind kind, Id primary, Id secondary, bool changed, std::string name) {
    if (traces_.empty()) return;
    TraceEvent event{steadyNowNs(), kind, graphCounterID_, primary, secondary, changed, std::move(name)};
    auto snapshot = traces_;
    for (auto& [id, cb] : snapshot) {
        (void)id;
        if (cb) cb(event);
    }
}

void Graph::recordProfile(Id id, std::uint64_t durationNs) {
    auto& p = profiles_[id.raw()];
    p.id = id;
    ++p.evaluations;
    p.totalDurationNs += durationNs;
}

ProfileSnapshot Graph::profileSnapshot() const {
    if (invalidated_) throw std::logic_error("Graph invalidated");
    ProfileSnapshot snap;
    snap.graphID = graphCounterID_;
    snap.transactions = transactionCount_;
    snap.updates = updateCount_;
    snap.changes = changeCount_;
    snap.nodes = nodeCount_ - liveIndirectNodes_;
    snap.subgraphs = liveSubgraphs_;
    snap.attributes.reserve(profiles_.size());
    for (const auto& [raw, profile] : profiles_) {
        (void)raw;
        snap.attributes.push_back(profile);
    }
    return snap;
}
}
