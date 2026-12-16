# Functional compatibility map

This document describes observable behavior implemented by AtomicGraph and
covered by its tests. It does not document another product's internal
implementation.

| Observable behavior | AtomicGraph implementation | Tests |
|---|---|---|
| Stale attribute handles are rejected after a slot is reused | `atg::Id` and graph handle validation | `tests/identity.cpp`, `tests/counters_state_handles.cpp` |
| Rule reads record dependencies; later writes update affected values | Evaluation and edge tracking | `tests/evaluation.cpp`, `tests/dependencies.cpp`, `tests/updates.cpp` |
| Subgraphs form a DAG and can be invalidated with observer notification | Subgraph lifecycle and context callbacks | `tests/subgraphs.cpp`, `tests/contexts_scopes_combinators.cpp`, `tests/invalidation_cache.cpp` |
| Cached values and nodes can be reused without reviving stale handles | Cache aging and identity generation | `tests/invalidation_cache.cpp`, `tests/lifecycle.cpp`, `tests/reservations.cpp` |
| Indirect attributes can be redirected; offset attributes project declared ranges | Indirect and offset attribute operations | `tests/offsets.cpp`, `tests/ranges.cpp`, `tests/hito6_subgraph_indirect.cpp` |
| C callers use opaque handles, registered type callbacks, and explicit error codes | Public `atg_*` API in `include/atomicgraph/atg_c.h` | `tests/c_abi_block1.c`, `tests/c_abi_block2.c`, `tests/c_abi_block3.c` |
| Trace listeners observe graph events and profile snapshots | AtomicGraph trace and profiling API | `tests/tracing_tree_debug.cpp`, `tests/hito7_trace_profile_archive.cpp` |
