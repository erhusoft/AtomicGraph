| Native symbol | Our file and function (atg::) | Status |
|---|---|---|
| AG::AttributeID | src/identity/id.h — atg::Id | different: 64 bits (32 index, 16 graph, 16 generation) by requirement; the original exposes 32-bit offsets |
| AG::data::zone::alloc_bytes | src/pages/zone.h — atg::Zone::allocate | ported: 512-byte pages, 24-byte header and side slow path from 257 bytes |
| AG::data::zone::alloc_slow | src/pages/zone.h — atg::Zone::allocate | ported: keeps the free tail and exhausts the current page when moving to a side page |
| AG::data::zone::alloc_bytes_recycle | src/pages/zone.h — atg::Zone::recycle | ported: exact size, alignment and most recent block |
| AG::data::zone::realloc_bytes | src/pages/zone.h — atg::Zone::reallocate | ported: in-place growth, or move and return the block |
| AG::data::zone::_free_bytes | src/pages/zone.h — atg::Zone::give | ported: rounding to 4 and minimum remainder of 8 |
| AG::Subgraph::Subgraph | src/subgraphs/subgraph.cpp — atg::Graph::makeSubgraph | ported: zone ownership and inherited context |
| AG::Subgraph::add_child | src/subgraphs/subgraph.cpp — atg::Graph::addChild | ported: DAG, multiple parents and two-bit tags |
| AG::Subgraph::remove_child | src/subgraphs/subgraph.cpp — atg::Graph::removeChild | ported: swap-remove |
| AG::Graph::add_input | src/attributes/edges.cpp — atg::Graph::recordRead | ported: inputs ordered by reservation and outputs on the source |
| AG::vector<InputEdge>::reserve_slow | src/attributes/edges.cpp — atg::Graph::recordRead | ported: initial capacity 2, doubling, 5 bytes per input |
| AG::vector<OutputEdge>::reserve_slow | src/attributes/edges.cpp — atg::Graph::recordRead | ported: initial capacity 2, doubling, 4 bytes per output |
| AG::Graph::value_ref | src/subgraphs/graph.h — atg::Graph::value | ported: lazy read with identity validation |
| AG::UpdateStack::update | src/evaluation/update.cpp — atg::Graph::update | different: explicit stack and C++20 coroutines to suspend reads, without nesting the system stack |
| AG::Graph::mark_changed | src/evaluation/update.cpp — atg::Graph::propagate | ported: iterative propagation through outputs |
| AG::Graph::allocate_value | src/evaluation/update.cpp — atg::Graph::commitValue | ported: lazy reservation, version and cut on explicit equality |
| AG::Subgraph::invalidate_now | src/invalidation/invalidate.cpp — atg::Graph::invalidate / flushInvalidations | ported: per-context cascade, unlinking and deferred release |
| AG::Graph::remove_all_inputs | src/cache/collection.cpp — atg::Graph::removeAllInputs | ported: disconnection that preserves input capacity |
| AG::Subgraph::cache_fetch | src/cache/access.h — atg::Graph::cached | ported: 280 bytes, 40 per type, hit and reuse of the oldest entry with age ≥2 |
| AG::NodeCache::collect | src/cache/node_cache.h — atg::NodeCache::collect | ported: aging of parked entries only, and expiration |
| AG::Graph::add_indirect_attribute | src/offsets/access.h — atg::Graph::indirect | ported: 40-byte reservation and immediate output edge on the source |
| AG::Graph::create_offset_attribute | src/offsets/access.h — atg::Graph::offset / slice | ported: 16-byte reservation, declared range and zero-offset shortcut |
| AG::Graph::add_input_dependencies | src/offsets/views.cpp — atg::Graph::reserveOutput / outputTarget | ported: walks through immutable offsets and reserves on a direct or mutable indirect |
| AG::Graph::resolve_offset | src/offsets/views.cpp — atg::Graph::refreshView | ported: resolution through the evaluation stack and dependencies |
| AG::Graph::invalidate_all_values | src/invalidation/values.cpp — atg::Graph::invalidateAllValues | ported: keeps values and forces the next evaluation of each rule |
| AG::Graph::value_set | src/subgraphs/graph.h — atg::Graph::set | ported: rejects indirects and writes to values with readers during evaluation |
| AG::Subgraph::apply | src/subgraphs/traversal.cpp — atg::Graph::forEach | ported: context, local pages, reverse marking order and deferred delivery |
| AG::Subgraph::update | src/subgraphs/traversal.cpp — atg::Graph::updateSubgraph | ported: flag gates, reverse candidates and iterative traversal |
| AG::Graph::compare_edge_values | src/offsets/changes.cpp — atg::Graph::recordViewChanges | different: declared layouts and ranges, C++ comparators; preserves intermediate A→B→A changes |
| AG::Node::update_self | src/subgraphs/graph.h — atg::Graph::stateful; src/cache/access.h — atg::Graph::cached | different: callable and state owned by C++, preserves value, identity and reservations on recycling |
| AG::data::zone | src/pages/pool.h — atg::PagePool::shared / take / give | ported: shared table, reuses the smallest free page first |
| AG::Subgraph::invalidate_and_delete_ | src/invalidation/invalidate.cpp — atg::Graph::invalidate | ported: unlinks parents and defers only the requested root |
| AG::Graph::invalidate_subgraphs | src/invalidation/invalidate.cpp — atg::Graph::flushInvalidations | ported: LIFO requests; all notifications delivered before release |
| AG::Graph::remove_removed_output | src/offsets/detach.cpp — atg::Graph::detachOffsetReaders; src/cache/collection.cpp — atg::Graph::freeNode | ported: disconnects readers without dirtying them; walks through offsets and stops at mutable indirects |
| AGGraphGetCounter / CounterQueryType | src/subgraphs/graph.cpp — atg::Graph::counter | ported: the 14 global and per-context selectors |
| AGValueState / AGValueOptions / AGChangedValueFlags | src/attributes/attribute.h — atg::ValueState / ValueOptions / ChangedValueFlags | ported: state bits, read options and changedValue |
| WeakAttribute / OptionalAttribute | src/attributes/attribute.h — atg::WeakAttribute / OptionalAttribute | ported: safe resolution of weak and optional handles inside and outside rules |
| AG::Graph::Context / AGGraphCreateShared | src/subgraphs/context.h — atg::GraphContext; src/subgraphs/graph.cpp — atg::Graph::makeSharedContext | ported: shared contexts with contextID, update callbacks and cross-context invalidation |
| Subgraph.current / SubgraphLease | src/subgraphs/scope.h — atg::SubgraphLease; src/subgraphs/graph.h — atg::Graph::withCurrent; src/subgraphs/subgraph.cpp — atg::Graph::currentSubgraph / setCurrentSubgraph | ported: thread-local scope and RAII subgraph lifetime |
| External / Focus / Map | src/rules/combinators.h — atg::Graph::external / focus / map | ported: external attributes without an initial value, and projections/transforms with equality cut |
| Storage::NodeTable | src/storage/node_table.h — atg::NodeTable | ported: 256-block slab + SoA arrays for propagation and heap-free cycle detection |
| AGTrace / Profiling | src/tracing/trace.h — atg::TraceRecorder / ProfileSnapshot; src/tracing/trace.cpp | ported: zero-cost fast-path traces and per-attribute evaluation profiling |
| AGTreeElement / AGTreeValue | src/tree/tree.h, src/tree/tree.cpp — atg::TreeElement / TreeValue | ported: per-subgraph element stack, keyed values and cleanup on invalidation |
| Graph+Description / SearchOptions | src/debug/description.h, src/debug/description.cpp — atg::Graph::findAttributes / description / dotDescription / jsonDescription / archiveJSON | ported: filtered search, text/DOT/JSON export and archive to disk |
| AGSubgraphIsAncestor / Parent / Child / Create2 | src/subgraphs/subgraph.cpp — atg::Graph::isAncestor / parentCount / parent / childCount / child / makeSubgraphWithTreeOwner | ported: iterative DAG inspection, child tags and per-subgraph treeOwner |
| AGAttributeValidate / AGGraphMutateAttribute | src/subgraphs/graph.cpp — atg::Graph::validate / mutateBody | ported: validation of live handles and body mutation with propagation and trace |
| AGGraphPrepareTrace / NamedEvent / .ag-trace / Global Profiling | src/tracing/trace.h, src/tracing/trace.cpp — atg::Graph::prepareTrace / registerNamedEvent / writeTraceFile / startGlobalProfiling / markProfile | ported: snapshot replay, event masks, per-subsystem registration, `.ag-trace` file, global profiling and marks |
| AGDebugServerStart / Stop / CopyURL / Run | src/debug/server.h, src/debug/server.cpp — atg::DebugServer::start / stop / url / poll | ported: cross-platform (POSIX / WinSock) non-blocking TCP server |
| AGGraphGetValue (C ABI external read) | src/subgraphs/graph.h, src/subgraphs/graph.cpp — atg::Graph::prepareExternalRead | C ABI helper: drains pending context `updateCallbacks` and calls `prefetchValue` on external `atg_attr_get_value` reads |
