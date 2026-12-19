// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  trace.h
//  Created by erhusoft on 2026-12-13.

#pragma once
#include "identity/id.h"
#include <any>
#include <chrono>
#include <cstdint>
#include <functional>
#include <string>
#include <vector>
namespace atg {
/// Removable token identifying a trace listener attached to a ``Graph``.
using TraceId = std::uint64_t;
/// Bitmask of enabled ``TraceEventKind`` values for a trace listener.
using TraceEventMask = std::uint32_t;
/// Mask enabling every ``TraceEventKind``.
inline constexpr TraceEventMask kTraceEventMaskAll = ~std::uint32_t{0};
/// Identifier returned by ``Graph::registerNamedEvent`` for subsystem-scoped custom events.
using NamedEventId = std::uint32_t;

/// Input edge option bits reported by ``TraceTable::nodeAddEdge`` (native
/// `IAGInputOptions` bit positions).
enum TraceInputOptions : std::uint8_t {
    /// The edge is read without prefetching its source on demand.
    traceInputUnprefetched = 1 << 0,
    /// The edge survives body re-evaluation even when the body stops reading it.
    traceInputAlwaysEnabled = 1 << 2,
};

/// Versioned trace table with the native AttributeGraph slot layout. Each slot
/// fires independently of the AtomicGraph event listeners when non-null, from
/// the same semantic site as the corresponding native event. Slots marked
/// *reserved* have no emission site yet (no behavioral counterpart in this
/// engine) but keep the struct layout stable.
struct TraceTable {
    /// Table version (which slot groups are populated).
    std::uint64_t version = 0;
    /// *Reserved:* installed on the graph. No emission site yet.
    std::function<void()> beginTrace, endTrace;

    std::function<void(Id, std::uint64_t)> beginSubgraphUpdate;
    std::function<void(Id)> endSubgraphUpdate;
    std::function<void(Id)> beginNodeUpdate;
    std::function<void(Id, bool)> endNodeUpdate;
    std::function<void(Id)> beginValueUpdate;
    std::function<void(Id, bool)> endValueUpdate;
    std::function<void()> beginGraphUpdate, endGraphUpdate;
    std::function<void(Id)> beginGraphInvalidation, endGraphInvalidation;
    std::function<void(Id)> beginModifyNode, endModifyNode;
    /// *Reserved:* custom event spans. No emission site yet.
    std::function<void(Id, const char*)> beginEvent, endEvent;

    /// *Reserved:* graph lifetime. Graphs may outlive table installation.
    std::function<void()> graphCreated, graphDestroy;
    std::function<void()> graphNeedsUpdate;
    std::function<void(Id)> subgraphCreated, subgraphDestroy;
    std::function<void(Id, Id)> subgraphAddChild, subgraphRemoveChild;

    std::function<void(Id)> nodeAdded;
    std::function<void(Id, Id, std::uint8_t)> nodeAddEdge;
    std::function<void(Id, Id)> nodeRemoveEdge;
    std::function<void(Id, Id, bool)> nodeSetEdgePending;
    std::function<void(Id, bool)> nodeSetDirty;
    std::function<void(Id, bool)> nodeSetPending;
    /// `value` is the stored `std::any` (typed access via `std::any_cast`).
    std::function<void(Id, const std::any&)> nodeSetValue;
    std::function<void(Id)> nodeMarkValue;
    std::function<void(Id)> indirectNodeAdded;
    std::function<void(Id, Id)> indirectNodeSetSource, indirectNodeSetDependency;

    std::function<void(const char*)> profileMark;
    /// *Reserved:* custom data-carrying events. No emission site yet.
    std::function<void(const char*)> customEvent;
    std::function<void(NamedEventId, Id)> namedEvent;
    std::function<void(std::uint64_t)> setDeadline;
    std::function<void()> passedDeadline;
    /// *Reserved:* comparison failure state. No emission site yet.
    std::function<void(Id)> compareFailed;
};

/// Event kinds emitted to attached trace listeners.
enum class TraceEventKind {
    /// A top-level update pass began.
    beginUpdate,
    /// A top-level update pass finished.
    endUpdate,
    /// A rule or view attribute was evaluated.
    updateAttribute,
    /// A value was committed to an attribute.
    setValue,
    /// An attribute was marked dirty during propagation.
    markDirty,
    /// A dependency edge was added from `secondary` (source) to `primary` (consumer).
    addEdge,
    /// A dependency edge was removed between `primary` (consumer) and `secondary` (source).
    removeEdge,
    /// An indirect attribute's source was updated (`primary` = indirect, `secondary` = new source or empty).
    setSource,
    /// An indirect attribute's producer dependency was updated (`primary` = indirect, `secondary` = dependency or empty).
    setDependency,
    /// An attribute's stored body was mutated via ``Graph::mutateBody`` (`primary` = attribute).
    mutateBody,
    /// A subgraph was created (`primary` = subgraph ID).
    createSubgraph,
    /// A subgraph began invalidation (`primary` = subgraph ID).
    invalidateSubgraph,
    /// A child subgraph edge was added (`primary` = parent, `secondary` = child).
    addChild,
    /// A child subgraph edge was removed (`primary` = parent, `secondary` = child).
    removeChild,
    /// `setNeedsUpdate()` was raised on the graph.
    setNeedsUpdate,
    /// A cooperative update deadline was installed.
    setDeadline,
    /// An active update deadline was observed to have passed.
    passedDeadline,
    /// A custom named event was recorded via ``Graph::recordNamedEvent``.
    namedEvent,
    /// A rule attribute began executing its body.
    beginUpdateAttribute,
    /// A subgraph began an update pass (`primary` = subgraph, `secondary.index` = flags).
    beginUpdateSubgraph,
};

/// Returns the single-bit ``TraceEventMask`` corresponding to `kind`.
constexpr TraceEventMask traceEventBit(TraceEventKind kind) {
    return std::uint32_t{1} << static_cast<std::uint32_t>(kind);
}

/// Returns a stable human-readable name for `kind`.
const char* traceEventKindName(TraceEventKind kind);

/// Single trace event recorded during graph execution.
struct TraceEvent {
    /// Monotonic steady-clock timestamp in nanoseconds.
    std::uint64_t timestampNs = 0;
    /// Category of the event.
    TraceEventKind kind = TraceEventKind::namedEvent;
    /// Process-wide identifier of the emitting ``Graph``.
    std::uint64_t graphID = 0;
    /// Primary node or subgraph identifier associated with the event (if any).
    Id primary;
    /// Secondary node or subgraph identifier associated with the event (if any).
    Id secondary;
    /// Whether a value change occurred (relevant for `setValue` / `updateAttribute`).
    bool changed = false;
    /// Optional event name (populated for ``TraceEventKind::namedEvent``).
    std::string name;
};

/// Convenience trace sink that records all emitted ``TraceEvent`` entries into a vector.
class TraceRecorder {
    std::vector<TraceEvent> events_;
public:
    /// Appends `event` to the recorded list.
    void record(const TraceEvent& event) { events_.push_back(event); }
    /// Returns a callable suitable for passing to ``Graph::addTrace``.
    std::function<void(const TraceEvent&)> callback() {
        return [this](const TraceEvent& e) { record(e); };
    }
    /// Returns all recorded events.
    const std::vector<TraceEvent>& events() const { return events_; }
    /// Clears all recorded events.
    void clear() { events_.clear(); }
};

/// Per-attribute evaluation timing statistics collected when profiling is enabled.
struct AttributeProfile {
    /// Attribute identifier.
    Id id;
    /// Number of times this attribute was evaluated while profiling was enabled.
    std::uint64_t evaluations = 0;
    /// Cumulative evaluation time in nanoseconds.
    std::uint64_t totalDurationNs = 0;
};

/// Timestamped mark recorded in a graph's profile.
struct ProfileMark {
    /// Monotonic steady-clock timestamp in nanoseconds.
    std::uint64_t timestampNs = 0;
    /// User-supplied label for the mark.
    std::string label;
};

/// Timed event span recorded between ``Graph::beginProfileEvent`` and
/// ``Graph::endProfileEvent``.
struct ProfileSpan {
    /// Monotonic steady-clock timestamp in nanoseconds when the span began.
    std::uint64_t beginNs = 0;
    /// Monotonic steady-clock timestamp in nanoseconds when the span ended.
    std::uint64_t endNs = 0;
    /// User-supplied label for the span.
    std::string label;
};

/// Point-in-time profiling snapshot of a ``Graph`` (`Graph+Profiling`).
struct ProfileSnapshot {
    /// Process-wide identifier of the graph.
    std::uint64_t graphID = 0;
    /// Total top-level rule transactions.
    std::uint64_t transactions = 0;
    /// Total updates started.
    std::uint64_t updates = 0;
    /// Total value changes committed.
    std::uint64_t changes = 0;
    /// Current live non-indirect node count.
    std::uint64_t nodes = 0;
    /// Current live non-root subgraph count.
    std::uint64_t subgraphs = 0;
    /// Per-attribute evaluation profiles collected since profiling was enabled or reset.
    std::vector<AttributeProfile> attributes;
    /// Profile marks recorded via ``Graph::markProfile``.
    std::vector<ProfileMark> marks;
    /// Closed event spans recorded via ``Graph::beginProfileEvent`` / ``Graph::endProfileEvent``.
    std::vector<ProfileSpan> spans;
};

/// Writes `events` to `path` in a deterministic line-oriented `.ag-trace` format.
bool writeTraceFile(const std::string& path, const std::vector<TraceEvent>& events);

/// Returns the current monotonic steady-clock time in nanoseconds.
inline std::uint64_t steadyNowNs() {
    auto now = std::chrono::steady_clock::now().time_since_epoch();
    return static_cast<std::uint64_t>(std::chrono::duration_cast<std::chrono::nanoseconds>(now).count());
}
}
