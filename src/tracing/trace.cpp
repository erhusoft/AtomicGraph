// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  trace.cpp
//  Created by erhusoft on 2026-12-13.

#include "subgraphs/graph.h"
#include <algorithm>
#include <atomic>
#include <filesystem>
#include <fstream>
#include <mutex>
namespace atg {
namespace {
std::atomic<bool> gGlobalProfiling{false};
std::atomic<std::uint64_t> gGlobalProfileEpoch{0};

struct NamedEventRegistry {
    std::mutex mutex;
    std::vector<std::pair<std::string, std::string>> entries;
};

NamedEventRegistry& namedEvents() {
    static NamedEventRegistry reg;
    return reg;
}
} // namespace

const char* traceEventKindName(TraceEventKind kind) {
    switch (kind) {
    case TraceEventKind::beginUpdate: return "begin_update";
    case TraceEventKind::endUpdate: return "end_update";
    case TraceEventKind::updateAttribute: return "update_attribute";
    case TraceEventKind::setValue: return "set_value";
    case TraceEventKind::markDirty: return "mark_dirty";
    case TraceEventKind::addEdge: return "add_edge";
    case TraceEventKind::removeEdge: return "remove_edge";
    case TraceEventKind::setSource: return "set_source";
    case TraceEventKind::setDependency: return "set_dependency";
    case TraceEventKind::mutateBody: return "mutate_body";
    case TraceEventKind::createSubgraph: return "create_subgraph";
    case TraceEventKind::invalidateSubgraph: return "invalidate_subgraph";
    case TraceEventKind::addChild: return "add_child";
    case TraceEventKind::removeChild: return "remove_child";
    case TraceEventKind::setNeedsUpdate: return "set_needs_update";
    case TraceEventKind::setDeadline: return "set_deadline";
    case TraceEventKind::passedDeadline: return "passed_deadline";
    case TraceEventKind::namedEvent: return "named_event";
    case TraceEventKind::beginUpdateAttribute: return "begin_update_attribute";
    case TraceEventKind::beginUpdateSubgraph: return "begin_update_subgraph";
    }
    return "unknown";
}

bool writeTraceFile(const std::string& path, const std::vector<TraceEvent>& events) {
    std::ofstream out(path, std::ios::out | std::ios::trunc);
    if (!out.is_open()) return false;
    out << "AGTRACE v1\n";
    for (const auto& ev : events) {
        out << ev.timestampNs
            << '\t' << traceEventKindName(ev.kind)
            << '\t' << ev.graphID
            << '\t' << ev.primary.index()
            << '\t' << ev.secondary.index()
            << '\t' << (ev.changed ? 1 : 0)
            << '\t' << ev.name << '\n';
    }
    return out.good();
}

TraceId Graph::addTrace(std::function<void(const TraceEvent&)> callback, TraceEventMask mask) {
    if (invalidated_) throw std::logic_error("Graph invalidated");
    auto id = nextTraceId_++;
    traces_.push_back(TraceListener{id, mask, std::move(callback)});
    return id;
}

void Graph::removeTrace(TraceId id) {
    std::erase_if(traces_, [&](const TraceListener& entry) { return entry.id == id; });
}

void Graph::prepareTrace(TraceId id) {
    if (invalidated_) throw std::logic_error("Graph invalidated");
    TraceListener target;
    bool found = false;
    for (const auto& entry : traces_) {
        if (entry.id == id) {
            target = entry;
            found = true;
            break;
        }
    }
    if (!found || !target.callback) return;

    auto send = [&](TraceEventKind kind, Id primary, Id secondary = {}) {
        if ((target.mask & traceEventBit(kind)) == 0) return;
        target.callback(TraceEvent{steadyNowNs(), kind, graphCounterID_, primary, secondary, false, {}});
    };

    for (const auto& slot : subgraphs_) {
        if (!slot.object) continue;
        send(TraceEventKind::createSubgraph, slot.object->id);
    }
    for (const auto& slot : subgraphs_) {
        if (!slot.object) continue;
        for (const auto& [childId, tag] : slot.object->children) {
            (void)tag;
            send(TraceEventKind::addChild, slot.object->id, childId);
        }
    }
    for (std::uint32_t i = 0; i < nodes_.size(); ++i) {
        if (!nodes_.isLiveIndex(i)) continue;
        auto& n = nodes_.at(i);
        settleInputs(n);
        for (const auto& e : n.inputs) {
            send(TraceEventKind::addEdge, n.id, e.source);
        }
        if (n.kind == NodeKind::indirect && n.source) {
            send(TraceEventKind::setSource, n.id, n.source);
        }
    }
}

NamedEventId Graph::registerNamedEvent(std::string subsystem, std::string name) {
    auto& reg = namedEvents();
    std::lock_guard<std::mutex> lock(reg.mutex);
    reg.entries.emplace_back(std::move(subsystem), std::move(name));
    return static_cast<NamedEventId>(reg.entries.size());
}

std::optional<std::pair<std::string, std::string>> Graph::namedEventInfo(NamedEventId id) {
    auto& reg = namedEvents();
    std::lock_guard<std::mutex> lock(reg.mutex);
    if (id == 0 || id > reg.entries.size()) return std::nullopt;
    return reg.entries[id - 1];
}

void Graph::recordNamedEvent(std::string name, Id subject) {
    if (traces_.empty()) return;
    emitTrace(TraceEventKind::namedEvent, subject, {}, false, std::move(name));
}

void Graph::recordNamedEvent(NamedEventId eventId, Id subject) {
    if (traces_.empty() && !(traceTable_ && traceTable_->namedEvent)) return;
    auto info = namedEventInfo(eventId);
    if (traceTable_ && traceTable_->namedEvent) traceTable_->namedEvent(eventId, subject);
    if (!info) return;
    emitTrace(TraceEventKind::namedEvent, subject, {}, false, info->first + ":" + info->second);
}

void Graph::emitTrace(TraceEventKind kind, Id primary, Id secondary, bool changed, std::string name) {
    if (traces_.empty()) return;
    auto bit = traceEventBit(kind);
    TraceEvent event{steadyNowNs(), kind, graphCounterID_, primary, secondary, changed, std::move(name)};
    auto snapshot = traces_;
    for (auto& entry : snapshot) {
        if (entry.callback && (entry.mask & bit) != 0) entry.callback(event);
    }
}

void Graph::startGlobalProfiling() { gGlobalProfiling.store(true, std::memory_order_relaxed); }
void Graph::stopGlobalProfiling() { gGlobalProfiling.store(false, std::memory_order_relaxed); }
bool Graph::isGlobalProfilingEnabled() { return gGlobalProfiling.load(std::memory_order_relaxed); }
void Graph::resetGlobalProfile() { gGlobalProfileEpoch.fetch_add(1, std::memory_order_relaxed); }

void Graph::markProfile(std::string label) {
    if (invalidated_) throw std::logic_error("Graph invalidated");
    if (traceTable_ && traceTable_->profileMark) traceTable_->profileMark(label.c_str());
    profileMarks_.push_back(ProfileMark{steadyNowNs(), std::move(label)});
}

void Graph::beginProfileEvent(std::string label) {
    if (invalidated_) throw std::logic_error("Graph invalidated");
    openProfileSpans_.push_back(ProfileSpan{steadyNowNs(), 0, std::move(label)});
}

void Graph::endProfileEvent() {
    if (invalidated_) throw std::logic_error("Graph invalidated");
    if (openProfileSpans_.empty()) throw std::logic_error("No open profile event");
    auto span = std::move(openProfileSpans_.back());
    openProfileSpans_.pop_back();
    span.endNs = steadyNowNs();
    profileSpans_.push_back(std::move(span));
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
    snap.marks = profileMarks_;
    snap.spans = profileSpans_;
    return snap;
}

void Graph::startTracing(std::string path, TraceEventMask mask) {
    if (invalidated_) throw std::logic_error("Graph invalidated");
    if (tracingActive_) throw std::logic_error("Tracing already active");
    if (path.empty()) {
        static std::atomic<std::uint64_t> nextFileId{1};
        path = (std::filesystem::temp_directory_path() /
                ("atg_trace_" + std::to_string(graphCounterID_) + "_" +
                 std::to_string(nextFileId.fetch_add(1)) + ".ag-trace"))
                   .string();
    }
    tracingPath_ = std::move(path);
    tracingMask_ = mask;
    tracingBuffer_.clear();
    tracingListener_ = addTrace([this](const TraceEvent& event) { tracingBuffer_.push_back(event); }, mask);
    tracingActive_ = true;
}

void Graph::syncTracing() {
    if (!tracingActive_) throw std::logic_error("Tracing is not active");
    if (!writeTraceFile(tracingPath_, tracingBuffer_)) throw std::runtime_error("Failed to write trace file");
}

void Graph::resetTracing() {
    if (!tracingActive_) throw std::logic_error("Tracing is not active");
    tracingBuffer_.clear();
}

void Graph::stopTracing() {
    if (!tracingActive_) return;
    if (!writeTraceFile(tracingPath_, tracingBuffer_)) throw std::runtime_error("Failed to write trace file");
    removeTrace(tracingListener_);
    tracingBuffer_.clear();
    tracingActive_ = false;
}

bool Graph::traceEventEnabled(TraceEventKind kind) const {
    return tracingActive_ && (tracingMask_ & traceEventBit(kind)) != 0;
}

void Graph::addTraceEvent(TraceEvent event) {
    if (invalidated_) throw std::logic_error("Graph invalidated");
    event.timestampNs = steadyNowNs();
    event.graphID = graphCounterID_;
    if (traces_.empty()) return;
    auto bit = traceEventBit(event.kind);
    auto snapshot = traces_;
    for (auto& entry : snapshot) {
        if (entry.callback && (entry.mask & bit) != 0) entry.callback(event);
    }
}
}
