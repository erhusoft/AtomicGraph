// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  update.cpp
//  Created by erhusoft on 2026-12-13.

#include <string>
#include "rules/context.h"
#include <unordered_set>

namespace {
// ATG_TRACE_NODE=1116 logs every dirty-bit transition for the tracked node indices.
bool nodeTracked(std::uint32_t idx) {
    static const char* env = std::getenv("ATG_TRACE_NODE");
    if (!env) return false;
    // Comma-separated list of node indices.
    std::string list(env);
    return list.find(std::to_string(idx)) != std::string::npos;
}
bool isSet(const char* variable, bool otherwise) {
    const char* value = std::getenv(variable);
    return value ? std::atoi(value) != 0 : otherwise;
}
/// How many times a rule can be on the stacks. One that needs itself and has no value runs again inside its own run,
/// which may give something without it.
constexpr unsigned maxRuns = 3;
} // namespace

namespace atg {
void Graph::markDirectOutputsPending(Id source) {
    if (!traceTable_ || !traceTable_->nodeSetEdgePending) return;
    for (auto out : node(source).outputs) {
        if (!contains(out)) continue;
        auto& consumer = nodes_.at(out.index());
        if (consumer.kind != NodeKind::direct) continue;
        for (auto& e : consumer.inputs) {
            if (e.source == source && !e.changed) {
                e.changed = true;
                traceTable_->nodeSetEdgePending(out, source, true);
                break;
            }
        }
    }
}
bool Graph::commitValue(Id id, std::any value) {
    auto& n = node(id);
    if (std::type_index(value.type()) != n.type) throw std::invalid_argument(std::string("Rule returned ") + value.type().name() + " instead of " + n.type.name() + " at " + std::to_string(id.index()));
    if (n.value.has_value() && n.equal(n.value, value)) {
        if (traceTable_ && traceTable_->nodeSetValue) traceTable_->nodeSetValue(id, value);
        return false;
    }
    if (!n.valueReservation.size)
        n.valueReservation = subgraph(n.owner).zone.allocate(n.valueLayout.reservation().size, n.valueLayout.reservation().alignment);
    if (!n.value.has_value() && n.needsInitialUpdate) { n.dirty = true; n.force = true; }
    // From here on `value` is the one before.
    n.value.swap(value); ++n.version; ++changeCount_;
    if (!traces_.empty()) emitTrace(TraceEventKind::setValue, id, {}, true);
    // The pointer addresses the stored std::any, which outlives the callback.
    if (traceTable_ && traceTable_->nodeSetValue) traceTable_->nodeSetValue(id, n.value);
    markDirectOutputsPending(id);
    // The views compare both values, and show the new one before anybody hears that the other one is gone.
    recordViewChanges(id, value);
    value.reset();
    if (!contains(id)) return true;
    if (n.extras && !n.extras->observers.empty()) {
        auto observers = n.extras->observers;
        for (auto& [obsId, cb] : observers) {
            (void)obsId;
            if (cb) cb();
        }
    }
    return true;
}
void Graph::propagate(Id id) {
    // Native propagation marks every active frame, including suspended update contexts.
    ++propagationEpoch_;
    // An indirect has no bit for the main thread, so the ones that were reached with it have an epoch of their own.
    const auto epoch = nodes_.nextVisitEpoch(), mainThreadEpoch = nodes_.nextVisitEpoch();
    auto markUnprefetched = [&](Id src) {
        // Looking for the edge of each reader costs as much as all its inputs.
        if (!node(src).hasUnprefetchedReaders) return;
        for (auto out : node(src).outputs) {
            if (!contains(out)) continue;
            for (auto& e : nodes_.at(out.index()).inputs) {
                if (!e.prefetches && e.source == src) e.changed = true;
            }
        }
    };
    auto mark = [&](Id next, bool mainThread, Id) {
        if (!contains(next)) return false;
        auto& n = nodes_.at(next.index());
        const bool direct = n.kind == NodeKind::direct;
        const bool mutableIndirect = n.kind == NodeKind::indirect;
        const bool firstVisit = !nodes_.isVisited(next.index(), epoch) && !nodes_.isVisited(next.index(), mainThreadEpoch);
        // The main-thread requirement can propagate into a reader already reached by another path, also through a view.
        const bool newlyMainThreadDirty = direct && mainThread && !n.mainThreadDirty;
        const bool newlyThroughView = mutableIndirect && mainThread && !nodes_.isVisited(next.index(), mainThreadEpoch);
        if (!firstVisit && !newlyMainThreadDirty && !newlyThroughView) return false;
        if (firstVisit || newlyThroughView) nodes_.markVisited(next.index(), newlyThroughView ? mainThreadEpoch : epoch);
        const bool wasDirty = n.dirty;
        n.mainThreadDirty |= newlyMainThreadDirty;
        if (nodeTracked(next.index()))
            std::fprintf(stderr, "[node %u] DIRTY set by mark-propagate (wasDirty=%d)\n", next.index(), wasDirty);
        n.dirty = true;
        markUnprefetched(next);
        if (!wasDirty) {
            ++invalidationCount_;
            markDirtyFlags(n.owner, n.flags);
            if (!traces_.empty() && n.kind == NodeKind::direct) emitTrace(TraceEventKind::markDirty, next, id, true);
            // Native only reports setDirty for rule attributes holding a value during propagation.
            if (traceTable_ && n.evaluate && n.value.has_value() && traceTable_->nodeSetDirty) {
                traceTable_->nodeSetDirty(next, true);
            }
        }
        // Native stops the walk at already-dirty nodes: only newly dirtied readers,
        // main-thread flag transitions, and MUTABLE INDIRECTS continue the traversal
        // (Compute's propagate_dirty sets their output edges unconditionally). Subtrees
        // beyond an already-dirty regular node re-validate on demand when read, so
        // eager marking through them is redundant and diverges from native order.
        // Native fires the cross-context invalidation callback synchronously inside
        // propagate_dirty for newly dirtied direct nodes and for mutable indirects
        // (even when already dirty) that carry a cross-context input and that some rule or
        // indirect reads, delivering the root invalidated attribute `id`. An offset that
        // nobody reads is not a reader.
        if (contains(next) && (mutableIndirect ? firstVisit : !wasDirty)
            && !node(next).terminalOutputs.empty() && node(next).hasCrossContextInput) {
            notifyCrossContextInvalidation(id, next);
        }
        return contains(next) && (mutableIndirect || !wasDirty || newlyMainThreadDirty);
    };
    markUnprefetched(id);
    struct Pending {
        Id source;
        bool mainThread;
    };
    // A view that moves gives its readers what there is behind it.
    const auto producer = producerOf(id);
    std::vector<Pending> pending{{id, contains(producer) && node(producer).mainThreadDirty}};
    std::vector<Id> offsets;
    // Callbacks reached from mark() may change the graph, so each walk iterates a snapshot.
    // Reuse the snapshot buffers instead of copying each visited output list.
    std::vector<Id> offsetReaders;
    std::vector<OutputEdge> readers;
    auto collectOffsets = [&](Id source) {
        if (!node(source).hasOffsetReaders) return;
        for (auto out : node(source).outputs)
            if (contains(out) && node(out).kind == NodeKind::offset) offsets.push_back(out);
    };
    while (!pending.empty()) {
        auto [source, mainThread] = pending.back();
        pending.pop_back();
        if (!contains(source)) continue;
        if (node(source).kind == NodeKind::offset) {
            const auto& outputs = node(source).outputs;
            offsetReaders.assign(outputs.begin(), outputs.end());
            for (auto it = offsetReaders.rbegin(); it != offsetReaders.rend(); ++it)
                if (mark(*it, mainThread, source)) pending.push_back({*it, mainThread || node(*it).mainThreadDirty});
            continue;
        }

        // Propagate to projection values as well as to the flattened reader list.
        collectOffsets(source);
        while (!offsets.empty()) {
            auto offset = offsets.back();
            offsets.pop_back();
            if (mark(offset, mainThread, source)) collectOffsets(offset);
        }

        // Notify all immediate readers in reverse slot order before visiting descendants.
        if (!contains(source)) continue;
        const auto& outputs = node(source).terminalOutputs;
        readers.assign(outputs.begin(), outputs.end());
        for (auto it = readers.rbegin(); it != readers.rend(); ++it) {
            const auto reader = it->reader;
            if (mark(reader, mainThread, source) && !node(reader).outputs.empty())
                pending.push_back({reader, mainThread || node(reader).mainThreadDirty});
        }
    }
}
bool Graph::hasValueInCycle(Id id) {
    ++cycleCount_;
    // A rule that runs again needs itself again: it is the same cycle.
    std::optional<bool> told;
    for (auto* update = activeUpdate_; update && !told; update = update->outer)
        told = update->functions->runsAgain(update->frames);
    if (!told.value_or(false)) {
        static const bool prints = isSet("ATG_PRINT_CYCLES", true), stops = isSet("ATG_TRAP_CYCLES", false);
        if (prints) std::fprintf(stderr, "=== AtomicGraph: cycle detected through attribute %llu ===\n",
                                 static_cast<unsigned long long>(id.raw()));
        if (stops) throw std::logic_error("Evaluation cycle");
    }
    return node(id).value.has_value() || takeInitialValue(id);
}
bool Graph::takeInitialValue(Id id) {
    if (!initialValue_) return false;
    auto value = initialValue_(*this, id);
    if (!value.has_value()) return false;
    commitValue(id, std::move(value));
    return true;
}
void Graph::update(Id target, bool dependenciesUpdated) {
    node(target);
    if (updating_) throw std::logic_error("Use co_await Context::read inside rules");
    if (!node(target).dirty && !node(target).pendingView) return;
    updating_ = true;
    if (!traces_.empty()) emitTrace(TraceEventKind::beginUpdate, target);
    struct Reset {
        Graph& graph;
        Id target;
        // Those of the update left aside while this one runs, if any.
        std::size_t suspended;
        ActiveUpdate* outer;
        ~Reset() {
            graph.updating_ = false;
            graph.suspended_.resize(suspended);
            graph.activeUpdate_ = outer;
            if (!graph.traces_.empty()) graph.emitTrace(TraceEventKind::endUpdate, target);
        }
    } reset{*this, target, suspended_.size(), activeUpdate_};
    // The handler of the main thread is asked for each read of a rule, and for what a view that is read depends on.
    enum class Push : std::uint8_t { input, viewSource, read };
    struct Frame {
        Id id;
        std::size_t next = 0;
        bool changed = false, started = false, cancelled = false;
        Push as = Push::input;
        // Of a view, or of a rule that is already running and needs itself.
        bool view = false, again = false, tracedBegin = false;
        // An indirect frame brings its dependency and its source up to date once each.
        bool dependencyUpdated = false, sourceUpdated = false;
        Id waiting, prefetched;
        std::size_t waitingIndex = std::string::npos;
        bool waitingSyncMainRef = false;
        std::unique_ptr<Context> context;
        std::optional<RuleTask> task;
        std::uint64_t changeCountBefore = 0;
        std::uint64_t propagationEpoch = 0;
        std::uint64_t cyclesBefore = 0;
        explicit Frame(Id value) : id(value) {}
    };
    std::vector<Frame> stack;
    struct ClearActive {
        Graph& graph;
        std::vector<Frame>& frames;
        ~ClearActive() {
            for (auto& f : frames) if (graph.contains(f.id)) graph.nodes_.leaveStack(f.id.index());
        }
    } clearActive{*this, stack};
    // Puts an attribute on the stack, unless it needs itself and there is a value to go on with.
    auto push = [&](Id id, Push as = Push::input) {
        const auto times = nodes_.timesInStack(id.index());
        const auto countRead = [&](const Node& read) {
            if (as != Push::input && read.mainThreadDirty && read.kind == NodeKind::direct) ++mainThreadUpdateCount_;
        };
        // To read a rule is an update, and the inputs that it brings up to date before it runs are part of it. Its function
        // is looked at first, also for an input: it is needed soon, and in a long chain it is not in the cache.
        const auto& pushed = node(id);
        if (pushed.evaluate && pushed.kind == NodeKind::direct && as != Push::input)
            ++updateCount_;
        const bool tracedBegin = as == Push::read && pushed.kind == NodeKind::direct && pushed.evaluate
            && traceTable_ && traceTable_->beginNodeUpdate;
        if (tracedBegin) traceTable_->beginNodeUpdate(id);
        bool again = false;
        if (times) {
            again = node(id).kind == NodeKind::direct;
            if (again && hasValueInCycle(id)) {
                countRead(node(id));
                if (tracedBegin && traceTable_ && traceTable_->endNodeUpdate) traceTable_->endNodeUpdate(id, false);
                return false;
            }
            // A view can be needed again each time that one of the two it follows runs.
            if (times >= (again ? maxRuns : 2 * maxRuns + 1)) throw std::logic_error("Evaluation cycle");
        }
        nodes_.enterStack(id.index());
        stack.emplace_back(id);
        stack.back().again = again;
        stack.back().as = as;
        // It has to run even if in the meantime, in a cycle, its rule runs and gives a value.
        countRead(pushed);
        stack.back().changed = pushed.force || !pushed.value.has_value();
        stack.back().view = pushed.kind != NodeKind::direct;
        // Those of the views from the target on.
        stack.back().dependencyUpdated = dependenciesUpdated
            && std::all_of(stack.begin(), stack.end(), [](const Frame& f) { return f.view; });
        stack.back().cyclesBefore = cycleCount_;
        stack.back().propagationEpoch = propagationEpoch_;
        stack.back().tracedBegin = tracedBegin;
        maxDepth_ = std::max(maxDepth_, stack.size());
        return true;
    };
    std::vector<Id>* deferredEnds = nullptr;
    auto pop = [&] {
        const auto id = stack.back().id;
        const bool tracedBegin = stack.back().tracedBegin;
        if (contains(id)) {
            auto& attribute = node(id);
            if (!attribute.dirty && !attribute.requiresMainThread) attribute.mainThreadDirty = false;
            nodes_.leaveStack(id.index());
        }
        stack.pop_back();
        if (tracedBegin && traceTable_ && traceTable_->endNodeUpdate) {
            if (deferredEnds) deferredEnds->push_back(id);
            else traceTable_->endNodeUpdate(id, false);
        }
    };
    static constexpr ActiveUpdate::Frames functions{
        [](void* frames) {
            // To read a view is to read what it depends on and then what it follows: a cancelled one does not stop the next.
            for (auto& f : *static_cast<std::vector<Frame>*>(frames)) f.cancelled |= !f.view || f.as == Push::input;
        },
        [](const void* frames) -> std::optional<bool> {
            const auto& all = *static_cast<const std::vector<Frame>*>(frames);
            if (all.empty()) return {};
            return all.back().cancelled;
        },
        [](const void* frames) -> std::optional<bool> {
            const auto& all = *static_cast<const std::vector<Frame>*>(frames);
            for (auto f = all.rbegin(); f != all.rend(); ++f)
                if (!f->view) return f->again;
            return {};
        }};
    ActiveUpdate active{&stack, &functions, activeUpdate_};
    activeUpdate_ = &active;
    push(target, Push::read);
    // Goes on until only `base` frames are left, or until a rule that needs the main thread has to run and there is a
    // handler to ask for it. Kept inline: updates without a handler, nearly all, should not pay for the second place that
    // calls it.
#if defined(__GNUC__)
    const auto run = [&](std::size_t base) __attribute__((always_inline)) {
#else
    const auto run = [&](std::size_t base) {
#endif
        while (stack.size() > base) {
            auto& f = stack.back(); auto& n = node(f.id);
            if (!f.started) {
                if (n.kind != NodeKind::direct) {
                    if (!f.cancelled && !f.dependencyUpdated && contains(n.dependency())
                        && (node(n.dependency()).dirty || node(n.dependency()).pendingView)) {
                        f.dependencyUpdated = true;
                        if (push(n.dependency(), f.as == Push::input ? Push::input : Push::read)) continue;
                    }
                    if (!f.cancelled && !f.sourceUpdated && contains(n.source)
                        && (node(n.source).dirty || node(n.source).pendingView)) {
                        f.sourceUpdated = true;
                        if (push(n.source, f.as == Push::input ? Push::input : Push::viewSource)) continue;
                    }
                    // A source left dirty by its own update is not pushed again: the view is as out of date as what it
                    // projects, and its readers see it dirty.
                    const bool projectsDirty = (contains(n.source) && node(n.source).dirty)
                        || (contains(n.dependency()) && node(n.dependency()).dirty);
                    if (nodeTracked(f.id.index()))
                        std::fprintf(stderr, "[node %u] dirty->%d by refresh-view\n", f.id.index(), (int)(f.cancelled || projectsDirty));
                    refreshView(f.id); n.dirty = f.cancelled || projectsDirty; n.force = f.cancelled;
                    n.cancelledUpdate = f.cancelled;
                    n.pendingView = false; pop(); continue;
                }
                // Without any value it has to run all the same. One that had to run anyway still has to.
                if (f.cancelled && (n.value.has_value() || takeInitialValue(f.id))) {
                    n.dirty = true; n.cancelledUpdate = true;
                    pop(); continue;
                }
                bool pushed = false;
                settleInputs(n);
                while (f.next < n.inputs.size()) {
                    auto& e = n.inputs[f.next]; auto& source = node(e.source);
                    // An indirect that follows nothing is no reason to run: if the rule reads it, it fails then.
                    if (source.kind != NodeKind::direct && !contains(producerOf(e.source))) {
                        f.prefetched = {}; ++f.next;
                        continue;
                    }
                    // Resume past this input even if its update leaves it dirty.
                    if (e.prefetches && f.prefetched != e.source && (source.dirty || source.pendingView)) {
                        // Native checks the owner of the resolved producer only when it would push it: a dirty
                        // producer whose subgraph is being invalidated is not updated, and the reader must re-run.
                        // A frame already on the stack keeps running even if its subgraph starts falling.
                        // Neither is one that waits for this reader to be up to date. If the rule still reads it, it is
                        // a cycle.
                        auto producer = e.source;
                        bool waits = false;
                        while (contains(producer) && node(producer).kind != NodeKind::direct && contains(node(producer).source)) {
                            const auto dependency = node(producer).dependency();
                            waits |= contains(dependency) && nodes_.timesInStack(dependency.index());
                            producer = node(producer).source;
                        }
                        waits |= contains(producer) && nodes_.timesInStack(producer.index());
                        if (waits || (contains(producer) && node(producer).kind == NodeKind::direct
                            && (node(producer).dirty || !node(producer).value.has_value()) && !isValid(node(producer).owner))) {
                            f.prefetched = {};
                            f.changed = true;
                            ++f.next;
                            continue;
                        }
                        f.prefetched = e.source;
                        push(e.source); pushed = true; break;
                    }
                    f.prefetched = {};
                    f.changed |= e.seen != source.version || e.changed || (!e.prefetches && source.dirty);
                    ++f.next;
                }
                if (pushed) continue;
                if (!n.evaluate || (!n.force && !f.changed && n.value.has_value())) {
                    bool wasDirty = n.dirty;
                    bool wasForce = n.force;
                    bool newDirty = n.evaluate && f.propagationEpoch != propagationEpoch_
                        && std::any_of(n.inputs.begin(), n.inputs.end(), [&](const auto& edge) {
                            const auto source = producerOf(edge.source);
                            return edge.prefetches && contains(source) && node(source).dirty;
                        });
                    bool initialExternal = !n.evaluate && n.needsInitialUpdate && n.value.has_value();
                    if (initialExternal && !traces_.empty()) {
                        emitTrace(TraceEventKind::beginUpdateAttribute, f.id);
                        emitTrace(TraceEventKind::updateAttribute, f.id, {}, false);
                    }
                    if (initialExternal) n.needsInitialUpdate = false;
                    if (wasDirty != newDirty && nodeTracked(f.id.index()))
                        std::fprintf(stderr, "[node %u] dirty %d->%d by skip-branch-validate\n", f.id.index(), wasDirty, newDirty);
                    n.dirty = newDirty;
                    n.force = false; n.bodyModified &= newDirty;
                    n.cancelledUpdate = false;
                    if (wasDirty && !n.dirty && (n.evaluate || initialExternal) && !traces_.empty()) emitTrace(TraceEventKind::markDirty, f.id, {}, false);
                    if (wasDirty && !n.dirty && n.evaluate && traceTable_ && traceTable_->nodeSetDirty) traceTable_->nodeSetDirty(f.id, false);
                    if (wasForce && !n.force && n.evaluate && traceTable_ && traceTable_->nodeSetPending) traceTable_->nodeSetPending(f.id, false);
                    pop(); continue;
                }
                if (mainThreadHandler_ && n.requiresMainThread) return false;
                for (auto& e : n.inputs) e.changed |= e.seen != node(e.source).version;
                f.changeCountBefore = changeCount_;
                if (!traces_.empty()) emitTrace(TraceEventKind::beginUpdateAttribute, f.id);
                f.context = std::make_unique<Context>(*this, f.id);
                if (traceTable_ && traceTable_->beginValueUpdate) traceTable_->beginValueUpdate(f.id);
                f.task.emplace(n.evaluate(*f.context)); f.started = true;
            }
            if (f.waiting) {
                // The edge recorded at the suspension is normally still where it was put.
                auto index = f.waitingIndex;
                if (index >= n.inputs.size() || n.inputs[index].source != f.waiting || n.inputs[index].always)
                    index = findInput(n, f.waiting).index;
                if (index != std::string::npos) {
                    auto& e = n.inputs[index];
                    e.changed |= e.seen != node(e.source).version;
                    e.seen = node(e.source).version;
                }
                propagateMainRef(f.id, f.waiting, f.waitingSyncMainRef);
                f.waiting = {}; f.waitingIndex = std::string::npos; f.waitingSyncMainRef = false;
            }
            f.task->promise().requested = {};
            f.task->promise().syncMainRef = false;
            auto startNs = isProfilingActive() ? steadyNowNs() : 0;
            evaluating_ = f.id;
            f.task->resume();
            evaluating_ = {};
            if (isProfilingActive()) recordProfile(f.id, steadyNowNs() - startNs);
            auto& promise = f.task->promise();
            if (promise.error) std::rethrow_exception(promise.error);
            if (!f.task->done()) {
                if (!promise.requested) throw std::logic_error("Rule suspended without a read");
                auto source = promise.requested; node(source);
                if (promise.dependency) {
                    evaluating_ = f.id;
                    f.waitingIndex = recordRead(f.id, source, true, false, true, true, promise.syncMainRef);
                    evaluating_ = {};
                }
                f.waiting = source;
                f.waitingSyncMainRef = promise.syncMainRef;
                if (node(source).dirty || node(source).pendingView) push(source, Push::read);
                continue;
            }
            bool committed = f.context->gaveChange();
            if (promise.result) committed |= commitValue(f.id, std::move(*promise.result));
            // In a cycle, a view may have been read before with the value of another run.
            if (committed && cycleCount_ != f.cyclesBefore) refreshViews(f.id);
            if (traceTable_ && traceTable_->endValueUpdate) traceTable_->endValueUpdate(f.id, committed);
            if (!traces_.empty()) emitTrace(TraceEventKind::updateAttribute, f.id, {}, committed || (changeCount_ != f.changeCountBefore));
            if (!n.value.has_value()) throw std::logic_error("Rule produced no value");
            bool anySourceStillDirty = false;
            settleInputs(n);
            // Native prunes unused inputs from the end of the edge vector. A cancelled run leaves them all: it may not have
            // read what the next one needs, and without them there would be no next one.
            const auto unused = [&f](const InputEdge& e) { return !e.read && !e.always && !f.cancelled; };
            Id kept;
            for (auto it = n.inputs.rbegin(); it != n.inputs.rend(); ++it) {
                auto& e = *it;
                // Also of the ones that go: the rule had them while they got out of date. A write behind a view that was read
                // leaves the view out of date, but there is nothing to run again unless a rule gives it its value.
                const Node* source = &node(e.source);
                const bool isView = source->kind != NodeKind::direct;
                if (isView) {
                    const auto producer = producerOf(e.source);
                    source = contains(producer) ? &node(producer) : nullptr;
                }
                // A view that follows nothing is never up to date.
                const bool srcDirty = e.prefetches && (!source || source->dirty)
                    && ((source && source->cancelledUpdate && !nodes_.timesInStack(source->id.index()))
                        || f.propagationEpoch != propagationEpoch_);
                if (srcDirty) anySourceStillDirty = true;
                const bool wasChanged = e.changed;
                // A cancelled update preserves input edges' changed/seen state so a real input change
                // still re-runs on the next read while clearing n.force (AGValueStatePending).
                if (!f.cancelled && !srcDirty) {
                    e.changed = false;
                    if (wasChanged && traceTable_ && traceTable_->nodeSetEdgePending) traceTable_->nodeSetEdgePending(f.id, e.source, false);
                }
                if (unused(e)) {
                    if (!traces_.empty()) emitTrace(TraceEventKind::removeEdge, f.id, e.source);
                    if (traceTable_ && traceTable_->nodeRemoveEdge) traceTable_->nodeRemoveEdge(f.id, e.source);
                    releaseOutput(e, f.id);
                    // It may still be there for another reason. Those with the same source are one after another.
                    const auto next = std::next(it);
                    if (e.source != kept && (next == n.inputs.rend() || next->source != e.source)) {
                        std::erase(node(e.source).outputs, f.id); parkIfUnreferenced(e.source);
                    }
                }
                else {
                    kept = e.source;
                    // A view that something else reads for this rule may be of one that has not given its first value yet.
                    if (!f.cancelled && !srcDirty && isView && source && source->hasValue()) settleView(e.source);
                    if (!f.cancelled) e.seen = node(e.source).version;
                }
            }
            std::erase_if(n.inputs, unused);
            // What is read from now on is for the next run, or for the one of the same rule that this one is inside of.
            if (!f.cancelled) for (auto& e : n.inputs) e.read = false;
            bool wasDirty = n.dirty;
            bool wasForce = n.force;
            if (nodeTracked(f.id.index()) && wasDirty != (f.cancelled || anySourceStillDirty))
                std::fprintf(stderr, "[node %u] dirty->%d by frame-complete\n", f.id.index(), (int)(f.cancelled || anySourceStillDirty));
            n.dirty = f.cancelled || anySourceStillDirty; n.force = false; n.bodyModified &= n.dirty;
            n.cancelledUpdate = f.cancelled;
            if (wasDirty && !n.dirty && !traces_.empty()) emitTrace(TraceEventKind::markDirty, f.id, {}, false);
            if (wasDirty && !n.dirty && traceTable_ && traceTable_->nodeSetDirty) traceTable_->nodeSetDirty(f.id, false);
            if (wasForce && !n.force && traceTable_ && traceTable_->nodeSetPending) traceTable_->nodeSetPending(f.id, false);
            pop();
        }
        return true;
    };
    while (!run(0)) {
        // The rest of what this read needs goes with it.
        auto base = stack.size() - 1;
        while (stack[base].as != Push::read) --base;
        std::vector<Id> ended;
        auto* previousDeferred = deferredEnds;
        deferredEnds = &ended;
        runInMainThread(stack.back().id, [&] { run(base); });
        deferredEnds = previousDeferred;
        if (traceTable_ && traceTable_->endNodeUpdate) {
            for (auto id : ended) traceTable_->endNodeUpdate(id, false);
        }
    }
}
void Graph::runInMainThread(Id waiting, const std::function<void()>& rest) {
    // Meanwhile there is none to ask.
    struct RestoreHandler {
        std::function<void(const std::function<void()>&)>& slot;
        std::function<void(const std::function<void()>&)> handler;
        ~RestoreHandler() { slot = std::move(handler); }
    } saved{mainThreadHandler_, std::exchange(mainThreadHandler_, {})};
    bool ran = false;
    withUpdate(waiting, [&] {
        struct HandlerFlag {
            bool& flag;
            bool previous;
            ~HandlerFlag() { flag = previous; }
        } handlerFlag{inMainHandler_, std::exchange(inMainHandler_, true)};
        saved.handler([&] {
            if (std::exchange(ran, true)) return;
            ++mainThreadUpdateCount_;
            inMainHandler_ = false;
            updating_ = true;
            evaluating_ = {};
            activeUpdate_ = activeUpdate_ ? activeUpdate_->outer : nullptr;
            struct Leave {
                Graph& graph;
                ~Leave() {
                    graph.updating_ = false;
                    graph.evaluating_ = {};
                }
            } leave{*this};
            rest();
        });
    });
    if (!ran) throw std::logic_error("MainThreadHandler did not execute update closure");
}
}
