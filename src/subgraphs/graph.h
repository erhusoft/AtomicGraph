// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  graph.h
//  Created by erhusoft on 2026-12-13.

#pragma once
#include "attributes/any_attribute.h"
#include "attributes/node.h"
#include "debug/description.h"
#include "identity/graph_tag.h"
#include "storage/node_table.h"
#include "subgraphs/context.h"
#include "subgraphs/scope.h"
#include "subgraphs/subgraph.h"
#include "tracing/trace.h"
#include "tree/tree.h"
#include <optional>
#include <string>
#include <type_traits>
#include <unordered_map>
struct atg_graph;

namespace atg {
/// Selectors for ``Graph::counter`` and ``GraphContext::counter``.
enum class CounterQueryType {
    /// Live non-indirect attributes.
    nodes,
    /// Reads of rules outside of any update, also through a view, and passes that bring something up to date.
    transactions,
    /// Updates started: one for each rule that is read and is out of date. Its inputs are brought up to date as part of it.
    updates,
    /// Changes: first values of inputs, writes and results that differ, and sources of indirects that are replaced.
    changes,
    /// Total non-indirect attributes ever created.
    createdNodes,
    /// Live non-root subgraphs.
    subgraphs,
    /// Total non-root subgraphs ever created.
    createdSubgraphs,
    /// Process-wide identifier of the context.
    contextID,
    /// Process-wide identifier of the graph.
    graphID,
    /// `1` while a rule owned by this context is running, `0` otherwise.
    contextThreadUpdating,
    /// `1` while any rule of this graph is running, `0` otherwise.
    threadUpdating,
    /// `1` if this context has `needsUpdate` raised, `0` otherwise.
    contextNeedsUpdate,
    /// `1` if the graph has `needsUpdate` raised, `0` otherwise.
    needsUpdate,
    /// Total main-thread updates started.
    mainThreadUpdates,
    /// Live dependency edges between attributes.
    edges,
    /// Values dirtied by propagation, explicit value invalidations, and subgraphs invalidated.
    invalidations,
};

/// Direction and scope flags for ``Graph::breadthFirstSearch`` (native `AGSearchOptions` bits).
enum GraphSearchOptions : std::uint32_t {
    /// Follow input dependency edges from each visited attribute.
    searchInputs = 1 << 0,
    /// Follow output dependency edges from each visited attribute.
    searchOutputs = 1 << 1,
    /// Visit neighbors in other graph contexts of the same storage.
    traverseGraphContexts = 1 << 2,
};

/// Single-threaded reactive attribute graph owning all nodes, subgraphs, and contexts.
///
/// Rules suspend on reads via C++20 coroutines (`co_await c.read(attr)`) over an explicit
/// evaluation stack, enabling arbitrary chain depth without system-stack recursion.
class Graph {
    friend struct ::atg_graph;
    friend class Context;
    friend class GraphContext;
    friend class SubgraphLease;
    GraphTag tag_;
    std::uint64_t graphCounterID_ = 0;
    std::uint64_t contextCounterID_ = 0;
    std::shared_ptr<GraphContext> defaultContext_;
    std::vector<std::weak_ptr<GraphContext>> sharedContexts_;
    std::uint32_t nextSubgraphContext_ = 2;
    template<class T> struct Slot {
        std::unique_ptr<T> object;
        std::uint16_t generation;
    };
    NodeTable nodes_{tag_.firstGeneration()};
    std::vector<Slot<Subgraph>> subgraphs_;
    std::vector<std::uint32_t> freeSubgraphs_;
    Id root_;
    /// The attribute that is being written from outside of a rule, if any.
    Id writing_;
    std::size_t maxDepth_ = 0;
    std::uint64_t listCounter_ = 0;
    bool updating_ = false, invalidating_ = false, ending_ = false, invalidated_ = false, needsUpdate_ = false, inMainHandler_ = false;
    /// An update under way and the one that was left aside for it to run, if any.
    struct ActiveUpdate {
        /// What is asked of its frames, whose type only the evaluation knows.
        struct Frames {
            void (*cancel)(void* frames);
            /// Whether the last one has been cancelled, if there is any left.
            std::optional<bool> (*wasCancelled)(const void* frames);
            /// Whether the last rule runs again because of a cycle, if there is any rule.
            std::optional<bool> (*runsAgain)(const void* frames);
        };
        void* frames;
        const Frames* functions;
        ActiveUpdate* outer;
        /// It is of ``withUpdate``: the attribute that reads is not running its rule.
        bool outsideRun = false;
    };
    ActiveUpdate* activeUpdate_ = nullptr;
    unsigned deferring_ = 0;
    /// The readers of the updates under way that ``clearUpdate`` or ``withoutUpdate`` left aside, from the outermost.
    /// Nothing is read on their behalf meanwhile, but what waits for the end of an update still waits for theirs. There is
    /// one of no reader while the update callbacks run.
    std::vector<Id> suspended_;
    /// Whether some update has not ended yet, be it left aside or not.
    bool insideUpdate() const { return updating_ || !suspended_.empty(); }
    Id recycling_, evaluating_;
    std::vector<Id> pendingInvalidations_;
    std::size_t nodeCount_ = 0;
    std::size_t createdNodeCount_ = 0;
    std::size_t liveIndirectNodes_ = 0;
    std::size_t createdIndirectNodes_ = 0;
    std::size_t liveSubgraphs_ = 0;
    std::size_t createdSubgraphs_ = 0;
    std::uint64_t transactionCount_ = 0;
    std::uint64_t updateCount_ = 0;
    std::uint64_t mainThreadUpdateCount_ = 0;
    std::uint64_t changeCount_ = 0;
    std::uint64_t invalidationCount_ = 0;
    std::uint64_t propagationEpoch_ = 0;
    /// How many times something was read from outside of any update. A context is told of what others change once between
    /// one and the next.
    std::uint64_t externalReadCount_ = 0;
    std::optional<std::chrono::steady_clock::time_point> deadline_;
    std::function<void(const std::function<void()>&)> mainThreadHandler_;
    ObserverId nextObserverId_ = 1;
    /// Keeps a callback and its event mask for graph tracing.
    struct TraceListener {
        TraceId id = 0;
        TraceEventMask mask = kTraceEventMaskAll;
        std::function<void(const TraceEvent&)> callback;
    };
    TraceId nextTraceId_ = 1;
    std::vector<TraceListener> traces_;
    bool profiling_ = false;
    std::unordered_map<std::uint64_t, AttributeProfile> profiles_;
    std::vector<ProfileMark> profileMarks_;
    std::vector<ProfileSpan> profileSpans_;
    std::vector<ProfileSpan> openProfileSpans_;
    std::function<std::string(const std::any&)> descriptionValueFormatter_;
    bool tracingActive_ = false;
    std::string tracingPath_;
    std::vector<TraceEvent> tracingBuffer_;
    TraceId tracingListener_ = 0;
    TraceEventMask tracingMask_ = kTraceEventMaskAll;
    std::unique_ptr<TraceTable> traceTable_;
    bool shouldRecordTree_ = false;
    TreeElementId nextTreeElementId_ = 1;
    std::unordered_map<TreeElementId, TreeElement> treeElements_;
    /// Notifies trace listeners subscribed to a graph event.
    void emitTrace(TraceEventKind kind, Id primary = {}, Id secondary = {}, bool changed = false, std::string name = {});

    /// Fires a trace-table slot when the table is installed and the slot is set.
    template<class Slot, class... Args> void emitNative(Slot& slot, Args&&... args) {
        if (traceTable_ && slot) slot(std::forward<Args>(args)...);
    }
    /// Returns the installed trace table or null.
    TraceTable* nativeTrace() { return traceTable_.get(); }
    /// Accumulates the execution time of an attribute evaluation.
    void recordProfile(Id id, std::uint64_t durationNs);
    /// Removes recorded tree elements owned by a subgraph.
    void clearSubgraphTree(Id sg);
    /// Checks whether an attribute ultimately depends on a rule.
    bool isRuleBacked(Id id) const;
    /// Whether an indirect attribute with a dependency is behind `id`, or is it.
    bool hasDependencyBehind(Id id) const;
    /// Whether some context other than `context` has not ended.
    bool hasContextBesides(const GraphContext& context) const;
    /// Checks whether a subgraph context is currently evaluating a rule.
    bool isContextUpdating(std::uint32_t sgContext) const;
    /// Marks a subgraph context as invalidated.
    void invalidateContext(std::uint32_t sgContext);
    void sortSubgraphsForInvalidation(std::vector<Id>& ids) const;
    /// Tells the context of `consumer` that `source`, of another one, has changed, unless it was told of some change since
    /// the last time that something was read from outside.
    void notifyCrossContextInvalidation(Id source, Id consumer);
    /// What a search goes through for `id`: what an offset is a part of, or the attribute itself.
    Id resolveForSearch(Id id) const;
    /// Returns the current subgraph or rejects a missing scope.
    Id requireCurrentSubgraph() const;
    /// Returns the live node for an attribute identifier.
    Node& node(Id id);
    /// Returns the live node for an attribute identifier.
    const Node& node(Id id) const;
    /// Returns the live subgraph for an identifier.
    Subgraph& subgraph(Id id);
    /// Returns the live subgraph for an identifier.
    const Subgraph& subgraph(Id id) const;
    /// Allocates an attribute node in its owning subgraph.
    Id createNode(Id owner, Layout body, Layout value, bool allocateValue, std::size_t header = 28);
    /// Records a dependency edge and its read options.
    /// Records an input edge and returns its index in the consumer's input vector.
    std::size_t recordRead(Id consumer, Id source, bool read, bool always, bool reserveOutput = true, bool prefetches = true, bool syncMainRef = false);
    /// Propagates `mainRef` and `syncMainRef` requirements from `source` to `consumer`.
    void propagateMainRef(Id consumer, Id source, bool syncMainRef);
    /// Most sorted runs an input vector keeps before they are merged.
    static constexpr std::size_t kMaxInputRuns = 32;
    struct FoundInput {
        /// Where it is, or `npos`.
        std::size_t index = std::string::npos;
        /// Whether `source` is among the inputs, be it the one looked for or another.
        bool isInput = false;
    };
    /// Finds the input that a read of `source` by `n` uses. A rule may have others with the same source, given by hand.
    FoundInput findInput(const Node& n, Id source, bool prefetches = true) const;
    /// Where the inputs with `source` begin, in those of a node that have been put in order.
    std::size_t firstInput(const Node& n, Id source) const;
    /// Merges the sorted runs of the inputs of `n` into one sorted vector.
    void settleInputs(Node& n);
    /// Resolves the terminal producer for an attribute output.
    Id outputTarget(Id source) const;
    /// Registers a reader in the propagation output slots of its resolved source.
    void registerOutput(Id target, Id reader, Id input);
    /// Releases the output reference held by an input edge.
    void releaseOutput(const InputEdge& edge, Id reader);
    /// The attributes of a subgraph in the order in which they are disconnected, and then let go.
    std::vector<Id> membersInRemovalOrder(Id owner) const;
    /// The members of `owner` with any of `flags`: newer pages first, and in each one the last that got its flags first.
    std::vector<Id> flaggedMembers(Id owner, std::uint8_t flags, bool onlyDirty = false) const;
    /// Calls who observes a subgraph that ends, and lets go of each one after it.
    void tellObservers(Id subgraph);
    /// Says that a subgraph ends, once.
    void traceEnd(Id subgraph);
    /// Takes a subgraph away from its parents and its children.
    void unlinkSubgraph(Id subgraph);
    /// Frees the place of a subgraph.
    void freeSubgraph(Id subgraph);
    /// Ends a subgraph, but none of its children, as a part of the end of the whole graph.
    void endAlone(Id subgraph);
    /// Rebuilds the source view of an indirect or offset attribute.
    void rebuildView(Id id);
    /// What following `given` comes to: the attribute behind it that is not an offset, and the part of it, or null if it
    /// is all of it. An offset may go while what it is a part of stays.
    std::pair<Id, std::shared_ptr<const Part>> placeOf(Id given) const;
    /// Makes an indirect attribute follow something else, or nothing, and leaves it out of date. Nobody is told.
    void moveView(Id id, Id source, std::shared_ptr<const Part> part);
    /// Makes an indirect attribute follow something else, or nothing, and tells who reads it.
    void redirect(Id id, Id source, std::shared_ptr<const Part> part);
    /// Makes an indirect attribute whose source goes follow its first one, or nothing if that one is gone too.
    ///
    /// This is no change for who read it: what it has is out of date only once what is followed now changes. The trace says
    /// nothing of it if it is `quiet`.
    void fallBack(Id id, bool quiet = false);
    /// Whether `id` is `other`, or follows it through views only.
    bool follows(Id id, Id other) const;
    /// Refreshes a view after its source or dependency changes.
    void refreshView(Id id);
    /// Records in the views of `id` whether what they show changed with its value, which was `before`.
    void recordViewChanges(Id id, const std::any& before);
    /// Detaches readers of an offset attribute.
    void detachOffsetReaders(Id id);
    /// Marks user flags dirty within a subgraph.
    void markDirtyFlags(Id subgraph, std::uint8_t flags);
    /// Adds flags to a subgraph summary.
    void addSummary(Id subgraph, std::uint8_t flags);
    /// Destroys an attribute node and releases its storage.
    void freeNode(Id id);
    /// Removes connections to surviving nodes while retaining node storage. The trace says nothing of it if it is `quiet`.
    void disconnectNode(Id id, bool quiet = false);
    /// Releases a node after its connections have been removed.
    void destroyNode(Id id);
    /// Removes all dependency inputs of an attribute.
    void removeAllInputs(Id id);
    /// Removes the input `source` of an attribute, if it has it.
    void removeInput(Id id, Id source);
    /// Parks a cached attribute when it has no readers.
    void parkIfUnreferenced(Id id);
    /// Evaluates a dirty attribute by its identifier.
    /// - Parameter dependenciesUpdated: For a view, whether what it depends on has already had its update, and so have those
    ///   of the views that it follows. They may still be out of date, if they were cancelled.
    void update(Id id, bool dependenciesUpdated = false);
    /// Propagates dirtiness from a changed attribute.
    void propagate(Id id);
    /// Asks the handler of the main thread to run the rest of an update.
    void runInMainThread(Id waiting, const std::function<void()>& rest);
    /// Commits a value and reports whether it changed.
    bool commitValue(Id id, std::any value);
    /// Tells of a cycle, and gives an attribute that needs itself the value to go on with if it has none.
    /// - Returns: Whether it has a value.
    bool hasValueInCycle(Id id);
    /// Gives an attribute without a value the one that its rule has to begin with, if there is any.
    bool takeInitialValue(Id id);
    /// What gives `id` its value: itself, or what is behind it if it is a view. It may no longer exist.
    Id producerOf(Id id) const {
        while (contains(id) && node(id).kind != NodeKind::direct) id = node(id).source;
        return id;
    }
    /// Brings a view that is out of date to the value that is behind it now, without running anything.
    void settleView(Id id);
    /// Brings to the value of `id` the views of it that are up to date with another one.
    void refreshViews(Id id);
    /// How many times an attribute has been found to need itself.
    std::uint64_t cycleCount_ = 0;
    std::any (*initialValue_)(const Graph& graph, Id id) = nullptr;
public:
    /// Marks all frames on the active update stack as cancelled, and those of the updates it was started from.
    ///
    /// It is also for an update that ``clearUpdate`` left aside, or that waits for the handler of the main thread. In an
    /// update callback there is nothing to cancel.
    void cancelUpdate() {
        if (!insideUpdate()) throw std::logic_error("No active update");
        for (auto* update = activeUpdate_; update; update = update->outer) update->functions->cancel(update->frames);
    }
    /// Returns `true` if the currently executing update frame has been cancelled, or the last one of those left aside.
    bool updateWasCancelled() const {
        if (!insideUpdate() || !activeUpdate_) throw std::logic_error("No active update");
        for (const auto* update = activeUpdate_; update; update = update->outer)
            if (const auto cancelled = update->functions->wasCancelled(update->frames)) return *cancelled;
        return false;
    }
    /// Creates a mutable indirect attribute forwarding reads to `source`.
    template<class T> Attribute<T> indirect(Id owner, Attribute<T> source);
    /// Creates an immutable offset attribute projecting a trivially copyable field of type `T` at byte `offset`.
    template<class S, class T> Attribute<T> offset(Id owner, Attribute<S> source, std::size_t offset);
    /// Creates an immutable offset attribute using a typed ``PointerOffset<S, T>``.
    template<class S, class T> Attribute<T> offset(Id owner, Attribute<S> source, PointerOffset<S, T> ptrOffset) {
        return offset<S, T>(owner, source, ptrOffset.bytes);
    }
    /// Creates a slice attribute reading `source` while comparing only the byte range `[offset, offset + size)`.
    template<class T> Attribute<T> slice(Id owner, Attribute<T> source, std::size_t offset, std::size_t size);
    /// Returns the source attribute ID of an indirect or offset attribute, or none if it follows nothing.
    ///
    /// For an indirect that was given an offset it is what the offset is a part of, however many there are in between.
    Id source(Id id) const { return node(id).source; }
    /// Returns the auxiliary producer dependency ID of a mutable indirect attribute.
    Id dependency(Id id) const { return node(id).dependency(); }
    /// Redirects a mutable indirect attribute to a new `source` attribute, or back to its first one if it is none.
    void setSource(Id id, Id source);
    /// Resets a mutable indirect attribute back to its initial source, or to nothing if that one is gone. Who reads it runs
    /// again even if it was there already.
    void resetSource(Id id);
    /// Sets or clears the auxiliary producer dependency of a mutable indirect attribute. Who reads it is out of date only
    /// if the new one is.
    void setDependency(Id id, Id dependency);
    /// Sets the 8-bit user flags on attribute `id` and updates subgraph flag summaries.
    void setFlags(Id id, std::uint8_t flags);
    /// Updates the subset of user flags selected by `mask` on attribute `id`.
    void setFlags(Id id, std::uint8_t flags, std::uint8_t mask);
    /// Sets the user-assigned index on subgraph `id`.
    void setSubgraphIndex(Id id, std::uint32_t index) { subgraph(id).index = index; }
    /// Returns the user-assigned index on subgraph `id`.
    std::uint32_t subgraphIndex(Id id) const { return subgraph(id).index; }
    /// Returns the 8-bit user flags of attribute `id`.
    std::uint8_t flags(Id id) const { return node(id).flags; }
    /// Returns `true` if `subgraph` or any descendant contains attributes matching `flags`.
    bool intersects(Id subgraph, std::uint8_t flags) const;
    /// Returns `true` if `subgraph` or any descendant has dirty attributes matching `flags`.
    bool isDirtySubgraph(Id subgraph, std::uint8_t flags) const;
    /// Iterates live attributes matching `flags` in `subgraph`'s context with deferred invalidation.
    void forEach(Id subgraph, std::uint8_t flags, const std::function<void(Id)>& body);
    /// Updates all dirty attributes matching `flags` reachable from `subgraph`.
    void updateSubgraph(Id subgraph, std::uint8_t flags = 255);
    /// Marks rule `id` dirty and forced, propagating dirtiness to its outputs. An input only gets another version.
    // With `again` false, an attribute that was already out of date is not announced a second time.
    void invalidateValue(Id id, bool again = true);
    /// Marks all rule attributes dirty and forced while preserving their cached values, and every input as changed for
    /// who reads it. Nobody is told.
    void invalidateAllValues();
    /// Invalidates `subgraph` and all same-context descendants, notifying observers before freeing nodes.
    void invalidate(Id subgraph);
    /// Supplies the allocation order recorded by an external engine.
    /// Without a key, teardown retains the stable slot order.
    void setSubgraphInvalidationOrderKey(Id id, std::uint64_t key) {
        subgraph(id).invalidationOrderKey = key;
    }
    /// Returns `true` if `id` is a live subgraph that has not started invalidating.
    bool isValid(Id id) const { return isLive(id) && !subgraph(id).falling; }
    /// Holds a subgraph, which ends as with `invalidate` when the last one of those who hold it lets it go. One that
    /// nobody has ever held goes on until it is invalidated, and the root as long as the graph.
    /// - Returns: What to give to `letGo` once, or `nullptr` if it is already ending because nobody held it.
    SubgraphHold* hold(Id id);
    /// Holds a subgraph no more. It may have ended already, and its graph too.
    ///
    /// The last one has to be let go where the graph is used; any other, from whatever thread.
    static void letGo(SubgraphHold* hold);
    /// Whether `id` is a subgraph that ends because nobody holds it any more.
    bool isLetGo(Id id) const { return subgraph(id).letGo; }
    /// Whether `id` was of a subgraph of this graph that has already been torn down.
    bool hasEnded(Id id) const {
        return id && id.graph() == tag_ && id.generation() >= tag_.firstGeneration() && id.index() < subgraphs_.size() && !isLive(id);
    }
    /// Flushes any queued subgraph invalidations when not inside an update or deferral scope.
    void flushInvalidations();
    /// Begins a deferred-invalidation scope; returns whether deferral was already active.
    bool beginDeferringInvalidation() { return deferring_++ != 0; }
    /// Ends a deferred-invalidation scope and flushes queued invalidations when the outermost scope closes.
    void endDeferringInvalidation(bool wasDeferring);
    /// Registers an invalidation callback on `id` and returns a removable ``ObserverId``.
    ObserverId onInvalidate(Id id, std::function<void()> callback);
    /// Unregisters a previously added invalidation observer from subgraph `id`.
    void removeObserver(Id id, ObserverId observerId);
    /// Runs a cache aging and expiration pass across all subgraphs.
    void collectCache(std::uint8_t maxAge = 255);
    /// Returns the graph's default ``GraphContext``.
    GraphContext& defaultContext();
    /// Creates a new shared ``GraphContext`` backed by this graph.
    std::shared_ptr<GraphContext> makeSharedContext();
    /// Returns the ``GraphContext/contextID()`` of the context through which `subgraph` was made. The root is of the one
    /// that the graph has from the start.
    std::uint64_t contextID(Id subgraph) const;
    /// Runs the update callbacks of the contexts that asked for one, unless an update has not ended yet.
    ///
    /// They run as if in an update with nothing to read for: the subgraphs that they invalidate go later. One that asks
    /// for another runs after it, unless that one was already waiting.
    void drainUpdateCallbacks();
    /// Returns the thread-local current subgraph if it is still valid, or null ``Id`` otherwise.
    static Id currentSubgraph();
    /// Sets `sg` as the thread-local current subgraph (or clears it if invalid).
    void setCurrentSubgraph(Id sg);
    /// Clears the thread-local current subgraph.
    static void clearCurrentSubgraph();
    /// Executes `fn` with `sg` bound as the thread-local current subgraph, restoring the previous binding on exit.
    template<class F> decltype(auto) withCurrent(Id sg, F&& fn) {
        if (!isValid(sg)) throw std::invalid_argument("Invalid subgraph for withCurrent");
        auto& slot = threadCurrentSubgraph();
        auto prev = slot;
        struct Restore {
            CurrentSubgraphSlot& target;
            CurrentSubgraphSlot saved;
            ~Restore() { target = saved; }
        } restore{slot, prev};
        slot = {this, sg};
        return std::forward<F>(fn)();
    }
    /// Queries a graph counter.
    std::uint64_t counter(CounterQueryType query) const;
    /// Returns the ``ValueState`` bitmask for attribute `id`.
    ValueState valueState(Id id) const;
    /// Returns `true` if attribute `id` currently has a materialized value.
    bool hasValue(Id id) const { return node(id).hasValue(); }
    /// Returns the value of attribute `id`, or what it shows of that of its source. Empty if there is none.
    ///
    /// The one of a view may point into the value of its source, and is good only until that changes.
    const std::any& valueOf(Id id) const;
    /// Marks this graph as needing an update.
    void setNeedsUpdate() {
        defaultContext().setNeedsUpdate();
    }
    /// Marks the graph dirty-update flag and emits `setNeedsUpdate` trace when `emit` is true.
    void markNeedsUpdateFromContext(bool emit) {
        if (invalidated_) throw std::logic_error("Graph invalidated");
        needsUpdate_ = true;
        if (emit && !traces_.empty()) emitTrace(TraceEventKind::setNeedsUpdate);
        if (emit && traceTable_ && traceTable_->graphNeedsUpdate) traceTable_->graphNeedsUpdate();
    }
    /// Attaches a trace listener filtered by `mask` and returns a removable ``TraceId``.
    TraceId addTrace(std::function<void(const TraceEvent&)> callback, TraceEventMask mask = kTraceEventMaskAll);
    /// Detaches a previously attached trace listener.
    void removeTrace(TraceId id);
    /// Replays a snapshot of all live subgraphs, edges, and indirect sources to listener `id`.
    void prepareTrace(TraceId id);
    /// Registers a named custom event under `subsystem` and returns its ``NamedEventId``.
    static NamedEventId registerNamedEvent(std::string subsystem, std::string name);
    /// Returns `(subsystem, name)` for a registered ``NamedEventId``, or `std::nullopt` if unknown.
    static std::optional<std::pair<std::string, std::string>> namedEventInfo(NamedEventId id);
    /// Emits a custom named trace event to all attached listeners.
    void recordNamedEvent(std::string name, Id subject = {});
    /// Emits a registered custom named trace event (`subsystem:name`) to all attached listeners.
    void recordNamedEvent(NamedEventId eventId, Id subject = {});
    /// Enables or disables per-attribute evaluation timing profiling on this graph.
    void setProfilingEnabled(bool enabled) { profiling_ = enabled; }
    /// Convenience alias for `setProfilingEnabled(true)` (`Graph.startProfiling`).
    void startProfiling() { setProfilingEnabled(true); }
    /// Convenience alias for `setProfilingEnabled(false)` (`Graph.stopProfiling`).
    void stopProfiling() { setProfilingEnabled(false); }
    /// Returns `true` if per-graph profiling is currently enabled.
    bool isProfilingEnabled() const { return profiling_; }
    /// Returns `true` if either per-graph or global profiling is active.
    bool isProfilingActive() const { return profiling_ || isGlobalProfilingEnabled(); }
    /// Enables process-wide profiling (`Graph.startProfiling()`).
    static void startGlobalProfiling();
    /// Disables process-wide profiling (`Graph.stopProfiling()`).
    static void stopGlobalProfiling();
    /// Returns `true` if process-wide profiling is currently enabled.
    static bool isGlobalProfilingEnabled();
    /// Resets global profiling epoch (`Graph.resetProfile()`).
    static void resetGlobalProfile();
    /// Records a timestamped profile mark on this graph.
    void markProfile(std::string label);
    /// Opens a timed profile event span with `label`; closed by ``endProfileEvent``.
    void beginProfileEvent(std::string label);
    /// Closes the innermost open profile event span; throws if no span is open.
    void endProfileEvent();
    /// Returns a ``ProfileSnapshot`` containing current counters and per-attribute timing profiles.
    ProfileSnapshot profileSnapshot() const;
    /// Clears accumulated per-attribute profiling statistics, marks, and spans.
    void resetProfile() { profiles_.clear(); profileMarks_.clear(); profileSpans_.clear(); openProfileSpans_.clear(); }
    /// Starts the continuous trace recorder, capturing events matching `mask` into `path`
    /// (written on ``syncTracing`` / ``stopTracing``). An empty path picks a file in the
    /// system temp directory. Throws if tracing is already active.
    void startTracing(std::string path = {}, TraceEventMask mask = kTraceEventMaskAll);
    /// Returns `true` while the continuous trace recorder is running.
    bool isTracingActive() const { return tracingActive_; }
    /// Returns the file path the continuous recorder writes to.
    const std::string& tracingPath() const { return tracingPath_; }
    /// Rewrites the recorder's file from the buffered events.
    void syncTracing();
    /// Discards the recorder's buffered events.
    void resetTracing();
    /// Flushes the buffered events to the recorder's file and stops recording.
    void stopTracing();
    /// Returns `true` while tracing is active and `kind` matches the recorder's event mask.
    bool traceEventEnabled(TraceEventKind kind) const;
    /// Emits a caller-built event to trace listeners and the continuous recorder.
    void addTraceEvent(TraceEvent event);
    /// Installs a native-schema trace table (a copy); slots fire from the same
    /// semantic sites as the corresponding native events.
    void setTraceTable(TraceTable table) { traceTable_ = std::make_unique<TraceTable>(std::move(table)); }
    /// Removes the installed trace table.
    void clearTraceTable() { traceTable_.reset(); }
    /// Returns `true` while a trace table is installed.
    bool hasTraceTable() const { return traceTable_ != nullptr; }
    /// Enables or disables automatic recording of attributes into active ``TreeElement``s.
    void setShouldRecordTree(bool enabled) { shouldRecordTree_ = enabled; }
    /// Returns `true` if tree recording is enabled.
    bool shouldRecordTree() const { return shouldRecordTree_; }
    /// Pushes a new ``TreeElement`` onto `subgraph`'s active tree stack and returns its ID.
    TreeElementId beginTreeElement(Id subgraph, Id value = {}, std::string typeName = {}, std::uint32_t flags = 0);
    /// Pops the active ``TreeElement`` from `subgraph`'s tree stack.
    void endTreeElement(Id subgraph);
    /// Attaches a keyed ``TreeValue`` to the active (or root) ``TreeElement`` of `subgraph`.
    void addTreeValue(Id subgraph, std::string key, Id attribute, std::string typeName = {}, std::uint32_t flags = 0);
    /// Returns the root ``TreeElementId`` of `subgraph`, or `0` if none has been created.
    TreeElementId treeRoot(Id subgraph) const;
    /// Returns the ``TreeElement`` identified by `id` (throws if not found).
    const TreeElement& treeElement(TreeElementId id) const;
    /// Visits the tree rooted at `subgraph` in pre-order, passing each element and its depth.
    void visitTree(Id subgraph, const std::function<void(const TreeElement&, std::size_t)>& visitor) const;
    /// Searches live attributes matching `options` (`SearchOptions`).
    std::vector<Id> findAttributes(const SearchOptions& options = {}) const;
    /// Breadth-first search over dependency edges starting at `start`.
    /// Only attributes with a value of their own are visited, `start` the first one. In the place of an offset
    /// goes what it is a part of. An indirect takes its turn without being visited: its input is what it
    /// follows, and its outputs are who reads it, not who reads what it follows. Only attributes that share the
    /// graph context of the one before are reached unless `traverseGraphContexts` is set.
    bool breadthFirstSearch(Id start, std::uint32_t options,
                            const std::function<bool(Id)>& predicate);
    /// Returns a human-readable text description of the graph's counters, subgraphs, and attributes.
    std::string description() const;
    /// Returns the native graph/dict v2 JSON description (debug server format).
    std::string graphDictDescription(bool includeValues = false) const;
    /// Installs a hook serializing stored values for ``description`` (used by adapters
    /// whose value types the engine does not know; returning an empty string falls back
    /// to the engine's default rendering).
    void setDescriptionValueFormatter(std::function<std::string(const std::any&)> formatter) {
        descriptionValueFormatter_ = std::move(formatter);
    }
    /// Returns the description with ``DescriptionOptions`` applied (values included, truncation).
    std::string description(const DescriptionOptions& options) const;
    /// Exports the graph's subgraphs and attribute dependencies in Graphviz DOT format.
    std::string dotDescription() const;
    /// Exports the graph's counters, subgraphs, nodes, and edges as a JSON string.
    std::string jsonDescription() const;
    /// Writes ``jsonDescription()`` to `path` (`Graph.archiveJSON(name:)`).
    bool archiveJSON(const std::string& path) const;
    /// Returns `true` if `setNeedsUpdate()` has been called since the last top-level rule read.
    bool needsUpdate() const { return needsUpdate_; }
    /// Returns `true` while an update pass is actively executing.
    bool isUpdating() const { return updating_; }
    /// Returns `true` if the entire graph has been invalidated.
    bool isInvalidated() const { return invalidated_; }
    /// Invalidates all subgraphs and nodes of the graph and marks the graph invalidated.
    ///
    /// Each subgraph ends with who observes it and what is in it before the next one, without its children.
    void invalidate();
    /// Saved active update state returned by ``clearUpdate`` and restored by ``setUpdate``.
    struct UpdateToken {
        bool updating = false;
        Id evaluating;
    };
    /// Suspends the active update context and returns a token for ``setUpdate``.
    ///
    /// Reads and writes work as they do outside of an update, and are not recorded as inputs. The update has not ended,
    /// though: invalidated subgraphs, update callbacks and the cache wait for it, and cancelling an update that starts
    /// meanwhile cancels it too.
    UpdateToken clearUpdate() {
        UpdateToken tok{updating_, evaluating_};
        if (updating_) suspended_.push_back(evaluating_);
        updating_ = false;
        evaluating_ = {};
        return tok;
    }
    /// Restores an update context previously suspended by ``clearUpdate``.
    void setUpdate(UpdateToken tok) {
        if (tok.updating && !updating_ && !suspended_.empty()) suspended_.pop_back();
        updating_ = tok.updating;
        evaluating_ = tok.evaluating;
    }
    /// Returns the attribute currently being evaluated on this graph, or empty ``Id``.
    Id currentAttribute() const { return evaluating_; }
    /// Returns `true` if the currently evaluating attribute had its body mutated.
    bool currentWasModified() const {
        return evaluating_ && contains(evaluating_) && node(evaluating_).bodyModified;
    }
    /// Executes `fn` with `id` installed as the active reader outside its own evaluation (`AnyRuleContext.update(body:)`).
    template<class F> decltype(auto) withUpdate(Id id, F&& fn) {
        if (node(id).kind != NodeKind::direct) throw std::logic_error("Non-direct attribute for withUpdate");
        static constexpr ActiveUpdate::Frames functions{
            [](void* cancelled) { *static_cast<bool*>(cancelled) = true; },
            [](const void* cancelled) -> std::optional<bool> { return *static_cast<const bool*>(cancelled); },
            [](const void*) -> std::optional<bool> { return {}; }};
        struct Guard {
            Graph& graph;
            bool updating;
            Id evaluating;
            std::size_t suspended;
            ActiveUpdate* outer;
            ~Guard() {
                graph.updating_ = updating; graph.evaluating_ = evaluating;
                graph.suspended_.resize(suspended); graph.activeUpdate_ = outer;
            }
        } guard{*this, updating_, evaluating_, suspended_.size(), activeUpdate_};
        if (updating_) suspended_.push_back(evaluating_);
        bool cancelled = false;
        ActiveUpdate active{&cancelled, &functions, activeUpdate_, true};
        activeUpdate_ = &active;
        updating_ = true;
        evaluating_ = id;
        return std::forward<F>(fn)();
    }
    /// Runs `fn` with the active update context suspended as ``clearUpdate`` does.
    template<class F> decltype(auto) withoutUpdate(F&& fn) {
        struct Guard {
            Graph& graph;
            UpdateToken token;
            ~Guard() { graph.setUpdate(token); }
        } guard{*this, clearUpdate()};
        return std::forward<F>(fn)();
    }
    /// Runs `body` with cooperative `deadline` in effect, restoring the previous deadline on exit.
    template<class F> decltype(auto) withDeadline(std::chrono::steady_clock::time_point deadline, F&& body) {
        struct Guard {
            std::optional<std::chrono::steady_clock::time_point>& slot;
            std::optional<std::chrono::steady_clock::time_point> prev;
            ~Guard() { slot = prev; }
        } guard{deadline_, deadline_};
        deadline_ = deadline;
        if (!traces_.empty()) emitTrace(TraceEventKind::setDeadline);
        if (traceTable_ && traceTable_->setDeadline) {
            traceTable_->setDeadline(std::chrono::duration_cast<std::chrono::nanoseconds>(
                                         deadline.time_since_epoch()).count());
        }
        return std::forward<F>(body)();
    }
    /// Returns `true` if a cooperative deadline is active and has passed.
    bool hasDeadlinePassed();
    /// Cancels the active update if the current deadline has passed.
    void cancelUpdateIfNeeded();
    /// Runs `body` with `handler` in charge of the rules that need the main thread (`Graph.withMainThreadHandler`).
    ///
    /// Each read asks it at most once, when the first of them is about to run, and goes on inside of what it gives to the
    /// handler until its end. What an indirect attribute depends on is a read of its own. What the handler does by itself
    /// is as in ``withoutUpdate``.
    template<class Handler, class Body>
    void withMainThreadHandler(Handler&& handler, Body&& body) {
        if (invalidated_) throw std::logic_error("Graph invalidated");
        struct Guard {
            std::function<void(const std::function<void()>&)>& slot;
            std::function<void(const std::function<void()>&)> prev;
            unsigned& deferring;
            ~Guard() { --deferring; slot = std::move(prev); }
        } guard{mainThreadHandler_, std::move(mainThreadHandler_), deferring_};
        mainThreadHandler_ = std::forward<Handler>(handler);
        ++deferring_;
        std::forward<Body>(body)();
    }
    /// Returns the number of main-thread updates (`CounterQueryType::mainThreadUpdates`).
    std::uint64_t mainUpdates() const { return counter(CounterQueryType::mainThreadUpdates); }
    /// Sets a custom equality comparison policy on attribute `id`.
    template<class T> void setComparisonMode(Attribute<T> a, ComparisonMode mode) {
        node(a.id).equal = makeComparator<T>(mode);
    }
    /// Sets a custom typed equality predicate `pred(const T&, const T&)` on attribute `a`.
    template<class T, class Pred> void setComparator(Attribute<T> a, Pred pred) {
        node(a.id).equal = [p = std::move(pred)](const std::any& lhs, const std::any& rhs) {
            return p(std::any_cast<const T&>(lhs), std::any_cast<const T&>(rhs));
        };
    }
    /// Prefetches (brings up to date) attribute `id` without returning its value (`Attribute.prefetchValue`).
    /// - Parameter dependenciesUpdated: See ``update(_:dependenciesUpdated:)``.
    void prefetchValue(Id id, bool dependenciesUpdated = false);
    /// Does what reading `id` from outside of any update begins with, and brings it up to date.
    void prepareExternalRead(Id id);
    /// Counts the read of a rule from outside of any update, and runs the update callbacks that waited for it.
    /// - Returns: Whether they ran.
    bool beginTransaction() {
        // What is read while an update is left aside belongs to it.
        if (insideUpdate()) return false;
        ++transactionCount_;
        if (!needsUpdate_) return false;
        drainUpdateCallbacks();
        return true;
    }
    /// ``beginTransaction`` for an indirect or an offset, if there is a rule behind it. First comes what each view on the
    /// way depends on, in an update of its own, which begins even with nothing to run.
    /// - Returns: Whether those are done, so that the read is only of what the view follows.
    bool beginTransaction(Id view) {
        // What is read while an update is left aside belongs to it.
        if (insideUpdate()) return false;
        bool outdated = false, hasRule = false;
        for (auto at = view; contains(at);) {
            const auto& n = nodes_.at(at.index());
            if (n.kind == NodeKind::direct) {
                hasRule = static_cast<bool>(n.evaluate);
                break;
            }
            if (const auto dependency = n.dependency(); contains(dependency)) {
                const auto& on = nodes_.at(dependency.index());
                outdated |= needsUpdate_ || on.dirty || on.pendingView || !on.hasValue();
            }
            at = n.source;
        }
        if (outdated) {
            updateDependencies(view);
            hasRule = isRuleBacked(view);
        }
        if (hasRule) beginTransaction();
        return true;
    }
    /// Brings what each view from `view` on depends on up to date, from the outside in. Each one is an update.
    void updateDependencies(Id view);
    /// Counts a read from outside of any update.
    void noteExternalRead() { ++externalReadCount_; }
    /// Registers a callback invoked whenever attribute `id` commits a new value; returns a removable ``ObserverId``.
    ObserverId onValueChanged(Id id, std::function<void()> callback);
    /// Removes a previously registered value-change observer from attribute `id`.
    void removeValueObserver(Id id, ObserverId observerId);
    /// Verifies all internal graph invariants (edges, owners, counters, subgraph DAG); throws on corruption.
    void verify() const;
    /// Resolves a type-erased ``AnyWeakAttribute`` to a live ``AnyAttribute``, or `std::nullopt` if freed.
    std::optional<AnyAttribute> resolve(AnyWeakAttribute weak) const {
        if (!weak.id || !contains(weak.id) || !hasLiveTerminal(weak.id)) return std::nullopt;
        return AnyAttribute{weak.id};
    }
    /// Returns the `std::type_index` of the value stored in type-erased attribute `attr`.
    std::type_index valueType(AnyAttribute attr) const { return node(attr.id).type; }
    /// Resolves a ``WeakAttribute`` to a live ``Attribute``, or `std::nullopt` if freed.
    template<class T> std::optional<Attribute<T>> resolve(WeakAttribute<T> weak) const {
        if (!weak.id || !contains(weak.id)) return std::nullopt;
        if (!hasLiveTerminal(weak.id)) return std::nullopt;
        return Attribute<T>{weak.id};
    }
    /// Fetches or creates a cached attribute in `owner` keyed by `(type, key)`.
    template<class T, class K, class F>
    Attribute<T> cached(Id owner, K key, F factory, std::type_index type = typeid(T));
    /// Looks up an existing cached attribute in `owner` without creating one.
    template<class T, class K>
    std::optional<Attribute<T>> cachedIfExists(Id owner, K key, std::type_index type = typeid(T));
    /// Creates a new graph with its default context and root subgraph.
    Graph();
    /// Destroys the graph and its owned contexts, subgraphs, and attributes.
    ~Graph();
    Graph(const Graph&) = delete;
    Graph& operator=(const Graph&) = delete;
    /// Returns the graph's root subgraph identifier.
    Id root() const { return root_; }
    /// Creates a new child subgraph under `parent` (defaulting to root) with optional invalidation `context`.
    Id makeSubgraph(Id parent = {}, std::optional<std::uint32_t> context = {});
    /// Creates a new child subgraph associated with a tree-owning attribute (`Subgraph(graph:attribute:)`).
    Id makeSubgraphWithTreeOwner(Id treeOwner, Id parent = {}, std::optional<std::uint32_t> context = {});
    /// Creates a standalone subgraph with no parent edge.
    Id makeStandaloneSubgraph(std::optional<std::uint32_t> context = {}, Id treeOwner = {});
    /// Returns the tree-owning attribute ID associated with subgraph `id` (or empty ``Id`` if none).
    Id treeOwner(Id id) const { return subgraph(id).treeOwner; }
    /// Adds an edge from `parent` to `child` with a 2-bit `tag`.
    ///
    /// Subgraphs can have each other, or themselves. One that is ending can still have new ties, which go with it, and
    /// nothing is done with a child that has ended. The root cannot be a child.
    void addChild(Id parent, Id child, std::uint8_t tag = 0);
    /// Removes the edge from `parent` to `child` (swap-remove).
    void removeChild(Id parent, Id child);
    /// Returns the list of `(child, tag)` pairs of subgraph `id`.
    std::vector<std::pair<Id, std::uint8_t>> children(Id id) const;
    /// Returns `true` if `ancestor` equals `descendant` or reaches it through its parents (iterative).
    bool isAncestor(Id ancestor, Id descendant) const;
    /// Returns the number of parent subgraphs of `id`, which is none if it has ended. The root does not count: it has every
    /// subgraph that is made without a parent.
    std::size_t parentCount(Id id) const;
    /// Returns the `index`-th of the parents that ``parentCount(_:)`` counts (throws `std::out_of_range` if out of bounds).
    Id parent(Id id, std::size_t index) const;
    /// Returns the number of child subgraphs of `id`.
    std::size_t childCount(Id id) const { return subgraph(id).children.size(); }
    /// Returns the `index`-th child subgraph of `id` and optionally writes its 2-bit tag to `tagOut`.
    Id child(Id id, std::size_t index, std::uint8_t* tagOut = nullptr) const;
    /// Returns `true` if `id` refers to a live attribute in this graph.
    bool contains(Id id) const;
    /// Returns `true` if attribute `id` has no value of its own: an offset or an indirect.
    bool isView(Id id) const { return node(id).kind != NodeKind::direct; }
    /// Returns `true` if `id` resolves to a live terminal attribute (false for indirects whose source died).
    bool hasLiveTerminal(Id id) const;
    /// Creates a type-erased `NodeKind::offset` node (used by the C ABI).
    /// - Parameter take: Leaves in its second argument the part of the first one, which may point into it.
    /// - Parameter equal: Compares two parts, both taken out of values of the same attribute.
    /// - Parameter start: Where the part begins.
    /// - Parameter fullRange: Whether the part is all of the value, and so changes whenever it does.
    Id createCustomOffset(
        Id owner,
        Id source,
        std::type_index valueType,
        Layout valueLayout,
        TakePart take,
        std::function<bool(const std::any&, const std::any&)> equal,
        std::size_t start = unknownStart,
        bool fullRange = false);
    /// Returns `true` if `id` refers to a live subgraph in this graph.
    bool isLive(Id id) const;
    /// Returns the total number of live attributes (direct, indirect, and offset).
    std::size_t nodeCount() const { return nodeCount_; }
    /// Returns the owning subgraph ID of attribute `id`.
    Id owner(Id id) const { return node(id).owner; }
    /// Returns the primary node/body reservation ``Block`` of attribute `id`.
    Block reservation(Id id) const { return node(id).reservation; }
    /// Returns the value reservation ``Block`` of attribute `id`.
    Block valueReservation(Id id) const { return node(id).valueReservation; }
    /// Returns the input-edge vector reservation ``Block`` of attribute `id`.
    Block inputBlock(Id id) const { return node(id).inputBlock; }
    /// Returns the output-edge vector reservation ``Block`` of attribute `id`.
    Block outputBlock(Id id) const { return node(id).outputBlock; }
    /// Returns the current input attribute IDs of `id`.
    std::vector<Id> inputs(Id id) const;
    /// Returns the current output attribute IDs of `id`.
    std::vector<Id> outputs(Id id) const { return node(id).outputs; }
    /// Explicitly registers a dependency edge from `source` to `consumer`. It is always one more, also if there are others.
    void addInput(Id consumer, Id source, bool always = false) {
        if (node(consumer).kind != NodeKind::direct) throw std::logic_error("Non-direct reader");
        recordRead(consumer, source, false, always);
    }
    /// Reads `source` for `reader`, in an update of its own. The rule of `reader` may be running, or not: it depends on
    /// `source` anyway, at least until it has run once more.
    ///
    /// The input is there before `source` is up to date: in a cycle the rule may run again meanwhile, and leave it out.
    /// Only for a reader that is up to date it comes after, so that what changes then is not new for it.
    /// A reader that does not prefetch `source` updates it only when it reads it, not before its rule runs; it runs again
    /// whenever `source` was invalidated.
    void readInput(Id reader, Id source, bool prefetches = true) {
        const auto update = [&](bool tells) {
            if (tells && needsUpdate_) drainUpdateCallbacks();
            withoutUpdate([&] { prefetchValue(source); });
        };
        if (!node(reader).dirty && findInput(node(reader), source, prefetches).index == std::string::npos) update(true);
        const auto& n = node(source);
        const bool outdated = n.dirty || n.pendingView || !n.hasValue();
        recordDynamicRead(reader, source, prefetches);
        const bool begins = needsUpdate_ && hasDependencyBehind(source);
        if (!outdated && !begins) return;
        // A view is out of date until it is read, but there may be nothing to run behind it.
        update(begins || (needsUpdate_ && needsRun(source)));
        propagateMainRef(reader, source, false);
    }
    /// Whether to read `id` some rule has to run, or at least to be looked at.
    bool needsRun(Id id) const {
        for (; node(id).kind != NodeKind::direct; id = node(id).source) {
            const auto dependency = node(id).dependency();
            if (!contains(node(id).source) || (contains(dependency) && node(dependency).dirty)) return true;
        }
        return node(id).dirty || !node(id).value.has_value();
    }
    /// Sets what gives the first value of an attribute that needs itself, or whose first run is cancelled before it
    /// begins. If it gives nothing, the rule runs.
    void setInitialValues(std::any (*function)(const Graph& graph, Id id)) { initialValue_ = function; }
    /// Records a dynamic read edge (`read = true`, pruned if unread in a later evaluation).
    void recordDynamicRead(Id consumer, Id source, bool prefetches = true, bool syncMainRef = false) {
        if (node(consumer).kind != NodeKind::direct) throw std::logic_error("Non-direct reader");
        recordRead(consumer, source, true, false, true, prefetches, syncMainRef);
    }
    /// Returns `true` if `source` (resolved through views) carries a main-thread reference.
    bool hasMainRef(Id source) const {
        Id terminal = source;
        while (contains(terminal) && node(terminal).kind != NodeKind::direct && contains(node(terminal).source))
            terminal = node(terminal).source;
        return contains(terminal) && node(terminal).mainRef;
    }
    /// Records a declared or discovered main-thread requirement on a reader.
    void requireMainThread(Id reader, bool declared = false) {
        auto& attribute = node(reader);
        attribute.requiresMainThread = true;
        attribute.mainThreadDirty |= declared;
        if (declared && !attribute.valueLayout.isPOD && !attribute.isAsync) attribute.mainRef = true;
    }
    /// Records that the value of a rule is as good in any thread, and does not carry main-thread references.
    void setAsync(Id rule) { node(rule).isAsync = true; node(rule).mainRef = false; }
    /// Stores an opaque body object on attribute `id`.
    void setBody(Id id, std::any body) { node(id).more().body = std::move(body); }
    /// Returns the opaque body object stored on attribute `id`.
    const std::any& body(Id id) const {
        static const std::any none;
        const auto& extras = node(id).extras;
        return extras ? extras->body : none;
    }
    /// Returns the function of rule attribute `id` if it is an `F`, or null.
    template<class F> const F* ruleFunction(Id id) const { return node(id).evaluate.template target<F>(); }
    /// Mutates the stored body of attribute `id`, optionally invalidating it, and emits a trace.
    void markDirectOutputsPending(Id source);
    void beginModify(Id id) {
        node(id);
        if (traceTable_ && traceTable_->beginModifyNode) traceTable_->beginModifyNode(id);
    }
    void endModify(Id id) {
        if (!traces_.empty()) emitTrace(TraceEventKind::mutateBody, id);
        if (traceTable_ && traceTable_->endModifyNode) traceTable_->endModifyNode(id);
    }
    void mutateBody(Id id, const std::function<void(std::any&)>& mutator, bool invalidating = true);
    /// Typed overload of ``mutateBody`` that mutates `std::any_cast<T&>(body)` in place.
    template<class T, class F> void mutateBody(Id id, F&& mutator) {
        mutateBody(id, [&](std::any& storage) {
            mutator(std::any_cast<T&>(storage));
        });
    }
    /// Validates that `id` refers to a live direct, indirect, or offset attribute (`Attribute.validate()`).
    void validate(Id id) const;
    /// Returns `true` if attribute `id` is marked dirty.
    bool isDirty(Id id) const { return node(id).dirty; }
    /// Returns the monotonically increasing value version of attribute `id`.
    std::uint64_t version(Id id) const { return node(id).version; }
    /// Returns the maximum explicit evaluation stack depth observed in this graph.
    std::size_t maxUpdateDepth() const { return maxDepth_; }
    /// Reads the value of `a`, lazily updating it if dirty (for external reads outside rules).
    template<class T> T value(Attribute<T> a) {
        if (invalidated_) throw std::logic_error("Graph invalidated");
        if (updating_) {
            if (evaluating_ && activeUpdate_ && activeUpdate_->outsideRun) {
                readInput(evaluating_, a.id);
                return stored(a);
            }
            throw std::logic_error("Use co_await Context::read inside rules");
        }
        noteExternalRead();
        auto& n = node(a.id);
        if (n.kind == NodeKind::direct) {
            if (n.evaluate) {
                bool refreshed = beginTransaction();
                if (n.dirty || !n.value.has_value()) {
                    update(a.id);
                    refreshed = true;
                }
                if (refreshed) return stored(a);
            } else if (!n.value.has_value()) {
                throw std::logic_error("External attribute has no value");
            }
            return std::any_cast<const T&>(n.value);
        }
        const bool dependenciesUpdated = beginTransaction(a.id);
        if (n.dirty || n.pendingView || !n.hasValue()) update(a.id, dependenciesUpdated);
        return stored(a);
    }
    /// Reads a live weak attribute, or returns no value if it has expired.
    template<class T> std::optional<T> value(WeakAttribute<T> weak) {
        auto resolved = resolve(weak);
        if (!resolved) return std::nullopt;
        return value(*resolved);
    }
    /// Reads a present optional attribute, or returns no value.
    template<class T> std::optional<T> value(OptionalAttribute<T> opt) {
        if (!opt.attribute) return std::nullopt;
        return value(*opt.attribute);
    }
    /// Reads an attribute and reports whether that read recomputed its value.
    template<class T> ChangedValue<T> changedValue(Attribute<T> a, ValueOptions options = ValueOptions::none) {
        auto before = node(a.id).version;
        auto v = value(a);
        bool ch = node(a.id).version != before;
        auto flags = ch ? ChangedValueFlags::changed : ChangedValueFlags::none;
        if (hasFlag(options, ValueOptions::inputOptionsSyncMainRef) && hasMainRef(a.id))
            flags = flags | ChangedValueFlags::requiresMainThread;
        return {std::move(v), ch, flags};
    }
    /// Reads a live weak attribute and reports whether its value changed.
    template<class T> std::optional<ChangedValue<T>> changedValue(WeakAttribute<T> weak, ValueOptions options = ValueOptions::none) {
        auto resolved = resolve(weak);
        if (!resolved) return std::nullopt;
        return changedValue(*resolved, options);
    }
    /// Reads a present optional attribute and reports whether its value changed.
    template<class T> std::optional<ChangedValue<T>> changedValue(OptionalAttribute<T> opt, ValueOptions options = ValueOptions::none) {
        if (!opt.attribute) return std::nullopt;
        return changedValue(*opt.attribute, options);
    }
    /// Writes a new `value` to direct attribute `a`, propagating dirtiness if it differs.
    template<class T> void set(Attribute<T> a, T value) {
        if (node(a.id).kind != NodeKind::direct) throw std::logic_error("Non-direct attribute");
        if (node(a.id).type != typeid(T)) throw std::invalid_argument("Invalid value type");
        if (evaluating_ && !inMainHandler_ && !node(a.id).terminalOutputs.empty())
            throw std::logic_error("Cannot write a value with readers during evaluation");
        const auto outer = std::exchange(writing_, a.id);
        struct Reset { Id& writing; Id outer; ~Reset() { writing = outer; } } reset{writing_, outer};
        // The value before may have been what held the subgraph of the attribute.
        if (commitValue(a.id, std::move(value)) && contains(a.id)) propagate(a.id);
    }
    /// Creates a stateful rule attribute in `owner` with an optional initial value.
    template<class T, class F> Attribute<T> stateful(Id owner, F function,
                std::optional<T> initial = {}, Layout body = {16, 8}, Layout valueLayout = Layout::of<T>()) {
        auto id = createNode(owner, body, valueLayout, initial.has_value());
        auto& n = node(id);
        n.type = typeid(T); n.valueLayout = valueLayout;
        n.equal = [](const std::any& a, const std::any& b) {
            return std::any_cast<const T&>(a) == std::any_cast<const T&>(b);
        };
        // A rule created with an initial value is up to date with that value: reading it
        // returns the initial value without running the body, and the body runs only
        // after invalidation (native AttributeGraph behavior).
        const bool initialized = initial.has_value() && !n.reused;
        if (initialized) { n.value = std::move(*initial); n.version = 1; }
        n.reused = false;
        n.evaluate = std::move(function); n.dirty = !initialized; n.force = !initialized;
        if (traceTable_ && traceTable_->nodeAdded) traceTable_->nodeAdded(id);
        if (initialized && traceTable_ && traceTable_->nodeSetValue) traceTable_->nodeSetValue(id, n.value);
        return {id};
    }
    /// Creates a rule attribute in `owner` evaluated by coroutine `function`.
    template<class T, class F> Attribute<T> rule(Id owner, F function, Layout body = {16, 8}, Layout valueLayout = Layout::of<T>()) {
        return stateful<T>(owner, std::move(function), {}, body, valueLayout);
    }
    /// Creates a rule attribute in the thread-local current subgraph.
    template<class T, class F> Attribute<T> rule(F function, Layout body = {16, 8}, Layout valueLayout = Layout::of<T>()) {
        return rule<T>(requireCurrentSubgraph(), std::move(function), body, valueLayout);
    }
    /// Creates a mutable input attribute in `owner` initialized to `value`.
    template<class T> Attribute<T> input(Id owner, T value, Layout body = {}, Layout valueLayout = Layout::of<T>()) {
        auto id = createNode(owner, body, valueLayout, true);
        auto& n = node(id);
        n.type = typeid(T); n.valueLayout = valueLayout;
        if (!n.reused) { n.value = std::move(value); n.version = 1; ++changeCount_; }
        n.reused = false;
        n.equal = [](const std::any& a, const std::any& b) {
            return std::any_cast<const T&>(a) == std::any_cast<const T&>(b);
        };
        if (!n.reused && traceTable_ && traceTable_->nodeSetValue) traceTable_->nodeSetValue(id, n.value);
        if (traceTable_ && traceTable_->nodeAdded) traceTable_->nodeAdded(id);
        return {id};
    }
    /// Creates a mutable input attribute in the thread-local current subgraph.
    template<class T> Attribute<T> input(T value, Layout body = {}, Layout valueLayout = Layout::of<T>()) {
        return input<T>(requireCurrentSubgraph(), std::move(value), body, valueLayout);
    }
    /// Creates an external input attribute in `owner` with no initial value until ``set`` is called.
    template<class T> Attribute<T> external(Id owner, Layout body = {}, Layout valueLayout = Layout::of<T>());
    /// Creates an external input attribute in the thread-local current subgraph.
    template<class T> Attribute<T> external(Layout body = {}, Layout valueLayout = Layout::of<T>());
    /// Creates a ``Focus`` rule in `owner` projecting member `member` of `root` with equality cut.
    template<class Root, class Member>
    Attribute<Member> focus(Id owner, Attribute<Root> root, Member Root::* member);
    /// Creates a ``Focus`` rule in the thread-local current subgraph.
    template<class Root, class Member>
    Attribute<Member> focus(Attribute<Root> root, Member Root::* member);
    /// Creates a ``Focus`` rule in `owner` projecting `root` through callable `projection`.
    template<class Root, class F>
    auto focus(Id owner, Attribute<Root> root, F projection)
        -> Attribute<std::remove_cvref_t<std::invoke_result_t<F&, const Root&>>>;
    /// Creates a callable ``Focus`` rule in the thread-local current subgraph.
    template<class Root, class F>
    auto focus(Attribute<Root> root, F projection)
        -> Attribute<std::remove_cvref_t<std::invoke_result_t<F&, const Root&>>>;
    /// Creates a ``Map`` rule in `owner` transforming `arg` through callable `transform` with equality cut.
    template<class Source, class F>
    auto map(Id owner, Attribute<Source> arg, F transform)
        -> Attribute<std::remove_cvref_t<std::invoke_result_t<F&, const Source&>>>;
    /// Creates a ``Map`` rule in the thread-local current subgraph.
    template<class Source, class F>
    auto map(Attribute<Source> arg, F transform)
        -> Attribute<std::remove_cvref_t<std::invoke_result_t<F&, const Source&>>>;
    /// Returns a const reference to the currently stored value of `a` without triggering an update.
    template<class T> const T& stored(Attribute<T> a) const {
        return std::any_cast<const T&>(valueOf(a.id));
    }
};
}

#include "cache/access.h"
#include "offsets/access.h"
