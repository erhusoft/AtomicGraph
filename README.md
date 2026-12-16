<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/atomicgraph-banner-dark.jpg">
    <source media="(prefers-color-scheme: light)" srcset="assets/atomicgraph-banner-light.png">
    <img alt="AtomicGraph" src="assets/atomicgraph-banner-light.png" width="600">
  </picture>
</p>

# AtomicGraph

[![License: Apache 2.0](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](LICENSE)

Reactive engine in C++20 with a **pure C ABI** (`include/atomicgraph/atg_c.h`) and a **Swift adapter** (`bindings/swift/`, module `AtomicGraph`), designed for functional parity with Apple's `AttributeGraph` and portable to any language with C FFI (Swift, Kotlin, Rust, Python, C#, etc.).

Repository: [github.com/erhusoft/AtomicGraph](https://github.com/erhusoft/AtomicGraph)

## Build and verification

```sh
cmake -S . -B build -DCMAKE_BUILD_TYPE=Debug
cmake --build build -j 4
ctest --test-dir build --output-on-failure
cmake -S . -B build-asan -DATG_SANITIZER=address
cmake --build build-asan -j 4
ctest --test-dir build-asan --output-on-failure
cmake -S . -B build-ubsan -DATG_SANITIZER=undefined
cmake --build build-ubsan -j 4
ctest --test-dir build-ubsan --output-on-failure
cmake -S . -B build-release -DCMAKE_BUILD_TYPE=Release
cmake --build build-release -j 4
ctest --test-dir build-release --output-on-failure
./build-release/atg_bench
```

The Swift adapter links against `build-release/libatg.a`, so build the Release configuration first:

```sh
cd bindings/swift
swift test -c release
```

`python3 tests/verify.py final` runs the three configurations and saves the
commands and their full output to `build/evidence/final.log`,
`build-asan/evidence/final.log` and `build-ubsan/evidence/final.log`.
UBSan is configured without recovery: any diagnostic fails the test.
CMake was not installed; it was installed with `brew install cmake`.

### Windows (ARM64 / x64: Clang, MSVC & Swift)

From a Visual Studio Developer Command Prompt (e.g., `vcvarsarm64.bat` or `vcvars64.bat`) with Ninja:

```bat
:: Clang (Debug / Release / UBSan)
cmake -S . -B build-win-clang-debug -G Ninja -DCMAKE_BUILD_TYPE=Debug -DCMAKE_C_COMPILER=clang -DCMAKE_CXX_COMPILER=clang++
cmake --build build-win-clang-debug -j 4
ctest --test-dir build-win-clang-debug --output-on-failure

cmake -S . -B build-release -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_C_COMPILER=clang -DCMAKE_CXX_COMPILER=clang++
cmake --build build-release -j 4
ctest --test-dir build-release --output-on-failure
build-release\atg_bench.exe

cmake -S . -B build-win-clang-ubsan-mt -G Ninja -DCMAKE_BUILD_TYPE=RelWithDebInfo -DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreaded -DCMAKE_C_COMPILER=clang -DCMAKE_CXX_COMPILER=clang++ -DATG_SANITIZER=undefined
cmake --build build-win-clang-ubsan-mt -j 4
ctest --test-dir build-win-clang-ubsan-mt --output-on-failure

:: MSVC (Debug / Release / ASan)
cmake -S . -B build-win-msvc-debug -G Ninja -DCMAKE_BUILD_TYPE=Debug -DCMAKE_C_COMPILER=cl -DCMAKE_CXX_COMPILER=cl
cmake --build build-win-msvc-debug -j 4
ctest --test-dir build-win-msvc-debug --output-on-failure

cmake -S . -B build-win-msvc-release -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_C_COMPILER=cl -DCMAKE_CXX_COMPILER=cl
cmake --build build-win-msvc-release -j 4
ctest --test-dir build-win-msvc-release --output-on-failure
build-win-msvc-release\atg_bench.exe

cmake -S . -B build-win-msvc-asan -G Ninja -DCMAKE_BUILD_TYPE=Debug -DCMAKE_C_COMPILER=cl -DCMAKE_CXX_COMPILER=cl -DATG_SANITIZER=address
cmake --build build-win-msvc-asan -j 4
ctest --test-dir build-win-msvc-asan --output-on-failure
```

For the Swift adapter on Windows (after building `build-release\atg.lib`):

```bat
cd bindings\swift
swift test --build-system native -c release
```

## Usage and ownership

```cpp
#include "src/rules/context.h"

atg::Graph graph;
auto source = graph.input<int>(graph.root(), 2);
auto doubled = graph.rule<int>(graph.root(), [source](atg::Context& c) -> atg::RuleTask {
    co_return (co_await c.read(source)) * 2;
});
auto result = graph.value(doubled);
graph.set(source, 3);
result = graph.value(doubled);
```

The whole engine lives in `atg`. The graph owns nodes, bodies, values and subgraphs.
Handles do not own the graph. Their identities contain a 32-bit index,
a 16-bit graph tag and a 16-bit generation. Tags are never recycled; a slot
exhausts its generations and is retired. A stale handle never names its replacement.
This deliberately differs from the original's public 32-bit offsets.

Single-thread use only, including the page table shared between graphs.
There is no synchronization, actor, scheduler or Windows support.
Callable captures must explicitly retain their dependencies.
Values are copyable; equality is declared through `operator==`.
The Comparison subsystem and its Swift reflection and policies are not ported.

Every read inside a rule uses `co_await c.read(attribute)`; with a second
argument of `false` it does not record a dependency. The callable suspends and
resumes without being repeated and without recursive evaluation on the system
stack. `Graph::value` is for external reads. `stateful<T>` accepts an optional
initial value; `c.previous<T>()`, `c.hasChanged()` and `c.anyInputsChanged()`
query the context. `co_return atg::keepValue` keeps the value and version.
Usage errors throw C++ exceptions instead of running Swift preconditions.

Body and value reservation layouts are separate arguments of
`input`, `rule` and `stateful`. By default an input body is empty,
a closure body is `{16,8}` and the value uses `sizeof(T), alignof(T)`.
Logical sizes different from the C++ objects can be declared:
`graph.input<std::string>(owner, "text", {}, {16,8})`.
A layout larger than 128 bytes or with `boxed=true` reserves a `{8,8}` pointer.
Closures and structures are not inspected through reflection.

Zones model reservations and positions; C++ objects live in separate typed
storage. Pages are 512 bytes with a 24-byte header.
A block of at least 257 bytes that does not fit takes side pages; if it fits it
stays in the current page, as in the original. Side pages do not replace
the current page. Only blocks of exact size and valid alignment are recycled.

`offset<S,T>` declares a stored field of trivially copyable types;
the caller guarantees that the range contains a valid `T`. `slice` reads the
whole value but compares the declared range. Projections of non-trivial
types are expressed with rules and typed access to their fields.
Mutable indirects allow redirection, reset and a producing dependency.
Writes to offsets and indirects are rejected.

The cache is per subgraph and explicit type. It reserves 280 bytes once and 40
per type; it tracks age and parking order, takes the oldest entry with age ≥2 and
preserves identity, value, flags and edge capacity while it is reused.
`cached` accepts a `type_index` to distinguish rule types with the same value.
Explicit invalidation and update run collection passes.
Invalidations requested from inside a rule wait for `flushInvalidations`,
an explicit update, another invalidation or the end of a deferral.
Notifications see all values that are still alive. External readers lose
the edges of released sources and keep their cached values.

## Source layout by responsibility

Each layer is split so that one file owns one concern. No public signature
changed when the files were split.

**C++ engine (`src/`)**

| File | Responsibility |
|---|---|
| `subgraphs/graph.h` / `graph.cpp` | `Graph` class: construction, contexts, node access, counters, observers, cancellation, `mutateBody`, `validate` |
| `subgraphs/subgraph.h` / `subgraph.cpp` | `Subgraph` data, `SubgraphLease`, current-subgraph scope, creation, DAG edges, parent/child/ancestor queries |
| `subgraphs/context.*`, `flags.cpp`, `traversal.cpp`, `scope.h` | `GraphContext`, flag summaries, update traversal, scopes |

**C ABI (`src/c_abi/`)**: `include/atomicgraph/atg_c.h` remains the only public header (ABI version 1.4). A type can be registered with `ATG_TYPE_FLAG_LAYOUT_PENDING`: until the adapter calls `atg_type_set_ready`, the engine compares it by bytes, as native does while the layout of a type is still being built. Building the layout and deciding when it is ready belong to the language adapter.

| File | Responsibility |
|---|---|
| `atg_c_internal.h` | Private: error translation, `TypeRecord`, `CValue`, handle structs and shared helpers |
| `atg_c_graph.cpp` | ABI version, graph lifecycle, type registration, shared contexts, counters, deferred invalidation |
| `atg_c_subgraph.cpp` | Subgraph lifecycle, DAG edges, observers, dirty/update queries |
| `atg_c_attr.cpp` | Input/indirect/offset/weak attributes, values, flags, cached reads |
| `atg_c_eval.cpp` | Rule and resumable-rule creation, evaluation context (`atg_eval_*`), cancellation |
| `atg_c_trace.cpp` | Tracing, profiling, tree recording, description/archive/search, debug server |

**Swift adapter (`bindings/swift/Sources/AtomicGraph/`)**

| File | Responsibility |
|---|---|
| `Graph.swift` | `Graph`, its extensions (profiling, counters, descriptions, cancellation), `ComparisonOptions`, `compareValues` |
| `Subgraph.swift` | `Subgraph`, update/dirty/observer extensions |
| `GraphContext.swift` | `GraphContext` |
| `Trace.swift` | `Trace` callback table and `Graph.addTrace` |
| `Attribute.swift` | `AnyAttribute`, `Attribute`, `AttributeFlags`, flag accessors |
| `Rule.swift` | `Rule`, `StatefulRule`, `ResumableRule` and rule creation |
| `RuleContext.swift` | `RuleContext`, `AnyRuleContext` |
| `IndirectAndOffset.swift` | `IndirectAttribute`, `WeakAttribute`, `PointerOffset` |
| `TypeBridge.swift` | Type registry and value policies |

## Delivery by steps

The failures were run before implementing the corresponding API; later
steps also extended the tests and common headers. The full outputs
of the green phases are in `build*/evidence/stepN.log`.
The initial and behavioral failures were shown in the conversation.

| Step | Status | Failure observed before | Green normal / ASan / UBSan | Map rows added, including extensions |
|---|---|---|---|---|
| 1. Base | done | `cmake: command not found` | 1/1, 1/1, 1/1 | 0; map initially empty |
| 2. Identity | done | `identity/id.h file not found` | 2/2, 2/2, 2/2 | 1 |
| 3. Pages | done | `pages/zone.h file not found` | 3/3, 3/3, 3/3 | 6 |
| 4. Subgraphs and nodes | done | `subgraphs/graph.h file not found` | 4/4, 4/4, 4/4 | 9 |
| 5. Rules and evaluation | done | `rules/context.h file not found`; then `Rule returned wrong type` | 5/5, 5/5, 5/5 | 5 |
| 6. Invalidation and cache | done | missing API; then notification, disconnection and reuse failures | 6/6, 6/6, 6/6 | 7 |
| 7. Offsets and indirects | done | missing API; then A→B→A range failure and `Indirect source has no value` | 7/7, 7/7, 7/7 | 6 |
| Milestone 1. Counters, ValueState and handles | done | Gap found in the audit vs `SwiftAttributeGraph` | 14/14, 14/14, 14/14 | 5 |
| Milestone 2. Contexts, scopes and combinators | done | `GraphContext`, `Subgraph::current`, `SubgraphLease`, `External`/`Focus`/`Map` | 15/15, 15/15, 15/15 | 6 |
| Milestone 3. SoA storage and performance | done | `NodeTable` slab+SoA, `O(1)` `NodeCache`/`Zone`, `Release` benchmarks | 15/15, 15/15, 15/15, 15/15 (`Release`) | 2 |
| Milestone 4. Tracing, Tree, Debug and `///` docs | done | `Trace`/`ProfileSnapshot`, `TreeElement`, `description`/`dot`/`json`, `///` docs | 16/16, 16/16, 16/16, 16/16 (`Release`) | 5 |

### `Release` benchmarks (`-O3`, macOS arm64 & Windows ARM64 VM)

Median via `./build-release/atg_bench` (macOS) and `atg_bench.exe` in a Windows ARM64 virtual machine running under Parallels on a Mac mini M1. The Windows results below are virtualized, not from native Windows ARM64 hardware.

| Workload | macOS arm64 (Apple Clang) | Windows ARM64 VM (Clang 21) | Windows ARM64 VM (MSVC 19.51) |
|---|---:|---:|---:|
| `create-inputs-rules` | 15.49 ms | 100.19 ms | 71.42 ms |
| `fan-out` | 68.02 ms | 255.55 ms | 157.87 ms |
| `equal-write-cut` | 52.61 ms | 188.85 ms | 132.78 ms |
| `hot-chain` | 75.67 ms | 297.67 ms | 194.65 ms |
| `subgraph-churn` | 68.22 ms | 160.18 ms | 173.66 ms |
| `hot-read-input` | **44.99 ms (4.50 ns/read)** | 64.33 ms (6.43 ns/read) | 65.16 ms (6.52 ns/read) |
| `hot-read-rule` | **44.69 ms (4.47 ns/read)** | 58.95 ms (5.90 ns/read) | 74.44 ms (7.44 ns/read) |
| `fan-in` | **80.47 ms** | 132.70 ms | 179.84 ms |
| `diamond-layers` | 69.52 ms | 231.82 ms | 133.76 ms |
| `cold-read-moderate` | 2.34 ms | 5.87 ms | 5.55 ms |

## Parity with Apple Native

- **29/29 CTest** in `Debug`, `Release`, `ASan` and `UBSan` on macOS arm64.
- **0 / 21,000 differences** between Apple Native and `AtomicGraph` C++ in the 7-phase differential probe, and 0 differences again in 7,000 seeds (1,000 per phase) after the dirty-bit fix in `e955e92`. The probe runs with `AG_ASYNC_LAYOUTS=0`, so it does not measure the cold window of native layouts (see below).
- **15 / 15 real traces** replayed with **0 problems**; **14/15** have the same set of events as Apple Native (`SAME_SET`, no missing and no extra). `transition-1..3` matched after `e955e92`: the engine used to clear the dirty bit of a node whose owner subgraph was being invalidated. `navigation-2` still differs (3 missing and 11 extra events); it also differs in `SwiftAttributeGraph` and the native recordings do not repeat each other in that scenario, so it is treated as not reproducible until a control run proves it. In every recording the number of exactly equal events is lower than the number of events in the same set; the rest differ in order.
- **10 / 10 Swift tests** passing on the `AtomicGraph` adapter (`bindings/swift/`).

### Known differences from Apple Native

None of these changes a result: values, the rules that run and the writes agree with native in everything measured. They are listed so nobody has to rediscover them.

| Difference | What we know |
|---|---|
| **Order of `dirtied` and `edges add` events** | Same set of events, different order, in all 15 replays. Native keeps that order in most runs (it differed between two native runs in 2 of 10 comparisons). The engine appends output edges and visits them from the end, as native does; the replayer evaluates a pending source before it records the read edge, which may explain part of it. Reversing that order in the replayer made the replays worse, so the cause is not closed. It is probably the same case that the Swift prototype tracked as difference #12: native reserves the room of the edge vectors inside the pages of a subgraph, and the enumeration order depends on that layout. The prototype closed part of it and never found the rest (requests larger than 51 inputs or 64 outputs were not modeled). This link is a likely cause, not a demonstrated one. |
| **Removing an output edge** | Native moves the last output into the freed slot, so the list order changes; the engine keeps the order (`std::erase`). Changing the engine alone did not change the replay order. Not changed yet. |
| **Counts native does not repeat** | Edges removed when several subgraphs are invalidated together differ between native recordings of the same scenario (`navigation`: 120, 123, 120). The order of `setValue` writes, update callbacks and changed-flag reads also differs between two native runs (6 of 10 comparisons). No parity is possible there. |
| **`navigation-2`** | 3 missing and 11 extra events; `navigation-1` and `-3` match. It also differs in the Swift prototype. |
| **Cold window of comparison layouts** | Native builds the layout of a type in the background and compares by bytes until it is ready. The differential probe runs with `AG_ASYNC_LAYOUTS=0`, so this window is not measured. The engine supports it (`ATG_TYPE_FLAG_LAYOUT_PENDING`, `atg_type_set_ready`); no adapter uses it yet. |

Which of these can be matched:

- **Cannot be matched.** The edge counts and the order of writes and callbacks that native does not repeat between its own runs. A number that Apple changes from one run to the next has no value to match; the control run of native against native is the evidence.
- **Could be matched, at a cost.** The order of `dirtied` and `edges add` events. Native repeats it, so it is decided by how native lays out the edges in its pages. The prototype matched part of it and did not find the rest. It is left as a known difference because the behaviour is the same and only the order of events changes.
- **Can be modeled.** The cold window of comparison layouts. The engine keeps the state; the adapter of each language decides when a layout is ready. It disappears with `AG_ASYNC_LAYOUTS=0`.

## Using the C ABI and bindings for other languages

The public boundary for any language is [`include/atomicgraph/atg_c.h`](include/atomicgraph/atg_c.h) (pure C, no C++ or Swift types).

### Key ABI concepts

1. **Opaque handles:** `atg_graph_t`, `atg_subgraph_t`, `atg_attr_t`, `atg_context_t` never expose the internal structure of nodes or subgraphs.
2. **Type descriptors (`atg_type_desc_t`):** each value type is registered with `size`, `align`, `copy`, `destroy` and `compare` callbacks and the native comparison mode (`0` bitwise, `1` indirect, `2` equatableUnlessPOD, `3` equatableAlways).
3. **Rules:** passed as a function pointer together with their opaque `context` and a `destroy` callback that releases the context when the node dies.
4. **Explicit ownership and errors:** all memory has an explicit owner and errors are returned as codes, without throwing C++ exceptions across the boundary.

### How to create bindings in another language

1. Build `AtomicGraph` with CMake (`cmake --build build-release`) and link against the resulting C library together with `include/atomicgraph/atg_c.h`.
2. Wrap `atg_type_desc_t` in your language to describe how to copy, destroy and compare native values (for example, using `bindings/swift/Sources/AtomicGraph/` as a reference).
3. Expose `Graph`, `Subgraph`, `Attribute`, `RuleContext` and `IndirectAttribute`, mapping their calls directly to the `atg_*` functions of `include/atomicgraph/atg_c.h`.

Commands for each phase: `cmake -S . -B build`, `cmake --build build -j 4`,
followed by `python3 tests/verify.py stepN`. Each run of the script configures,
builds and runs CTest in normal, ASan and UBSan, in that order.
The lifecycle extensions passed 8/8 in all three configurations;
the current suite contains 29 CTest targets (24 C++ suites and 5 C ABI tests), each with several scenarios.
The final output line in each configuration is `100% tests passed out of 29`.

The tests adapt scenarios from IdentityTests, ReusedAttributeIdentityTests,
EdgeVectorPageTests, CacheAndSidePageReservationTests, NativeBodyLayoutTests,
SubgraphTests, SubgraphDAGTests, SubgraphDirtyUpdateGateTests,
RuleTests, StatefulRuleTests, ColdChainDepthTests, ReadOptionsTests,
CancellationTests, InvalidateAllValuesTests, DeferredInvalidationDeliveryTests,
WriteDuringUpdateTests, NodeCacheAndUpdateCallbackTests, CacheRecyclingTests,
IndirectTests, OffsetAttributeTests, OffsetReservationSizeTests,
IndirectOutputEdgeReservationTests and OffsetIndirectEdgeCompareTests.
The probes and the ABI boundary of those suites are not carried over.
Cold chains of 30,000 rules, 10,000 indirects and 20,000 subgraphs are checked.

## Files and lines

Counts of the current state of the maintained sources (`probes/` and generated
build artifacts, which are ignored by git, are excluded).

| File | Lines |
|---|---:|
| `.gitignore` | 3 |
| `CMakeLists.txt` | 67 |
| `NATIVE-MAP.md` | 50 |
| `README.md` | 346 |
| `bindings/swift/Package.swift` | 35 |
| `bindings/swift/Sources/AtomicGraph/Attribute.swift` | 202 |
| `bindings/swift/Sources/AtomicGraph/Graph.swift` | 238 |
| `bindings/swift/Sources/AtomicGraph/GraphContext.swift` | 49 |
| `bindings/swift/Sources/AtomicGraph/IndirectAndOffset.swift` | 194 |
| `bindings/swift/Sources/AtomicGraph/Rule.swift` | 324 |
| `bindings/swift/Sources/AtomicGraph/RuleContext.swift` | 88 |
| `bindings/swift/Sources/AtomicGraph/Subgraph.swift` | 166 |
| `bindings/swift/Sources/AtomicGraph/Trace.swift` | 58 |
| `bindings/swift/Sources/AtomicGraph/TypeBridge.swift` | 115 |
| `bindings/swift/Sources/CAtomicGraph/include/CAtomicGraph.h` | 6 |
| `bindings/swift/Sources/CAtomicGraph/module.modulemap` | 4 |
| `bindings/swift/Tests/AtomicGraphTests/Block1AdapterTests.swift` | 118 |
| `bindings/swift/Tests/AtomicGraphTests/Block2AdapterTests.swift` | 100 |
| `bindings/swift/Tests/AtomicGraphTests/Block3AdapterTests.swift` | 58 |
| `include/atomicgraph/atg_c.h` | 1017 |
| `src/attributes/any_attribute.h` | 110 |
| `src/attributes/attribute.h` | 145 |
| `src/attributes/edges.cpp` | 42 |
| `src/attributes/node.h` | 57 |
| `src/c_abi/atg_c_attr.cpp` | 400 |
| `src/c_abi/atg_c_eval.cpp` | 211 |
| `src/c_abi/atg_c_graph.cpp` | 224 |
| `src/c_abi/atg_c_internal.h` | 277 |
| `src/c_abi/atg_c_subgraph.cpp` | 170 |
| `src/c_abi/atg_c_trace.cpp` | 337 |
| `src/cache/access.h` | 37 |
| `src/cache/collection.cpp` | 62 |
| `src/cache/node_cache.h` | 136 |
| `src/debug/description.cpp` | 155 |
| `src/debug/description.h` | 24 |
| `src/debug/server.cpp` | 215 |
| `src/debug/server.h` | 36 |
| `src/debug/verify.cpp` | 90 |
| `src/evaluation/update.cpp` | 254 |
| `src/identity/id.h` | 46 |
| `src/invalidation/invalidate.cpp` | 140 |
| `src/invalidation/values.cpp` | 31 |
| `src/offsets/access.h` | 67 |
| `src/offsets/changes.cpp` | 23 |
| `src/offsets/detach.cpp` | 28 |
| `src/offsets/views.cpp` | 87 |
| `src/pages/pool.h` | 30 |
| `src/pages/zone.h` | 126 |
| `src/rules/combinators.h` | 85 |
| `src/rules/context.h` | 128 |
| `src/rules/task.h` | 72 |
| `src/storage/node_table.h` | 116 |
| `src/subgraphs/context.cpp` | 62 |
| `src/subgraphs/context.h` | 72 |
| `src/subgraphs/flags.cpp` | 46 |
| `src/subgraphs/graph.cpp` | 296 |
| `src/subgraphs/graph.h` | 715 |
| `src/subgraphs/scope.h` | 62 |
| `src/subgraphs/subgraph.cpp` | 159 |
| `src/subgraphs/subgraph.h` | 53 |
| `src/subgraphs/traversal.cpp` | 64 |
| `src/tracing/trace.cpp` | 190 |
| `src/tracing/trace.h` | 154 |
| `src/tree/tree.cpp` | 80 |
| `src/tree/tree.h` | 47 |
| `tests/base.cpp` | 7 |
| `tests/bench.cpp` | 191 |
| `tests/c_abi_block1.c` | 603 |
| `tests/c_abi_block2.c` | 283 |
| `tests/c_abi_block3.c` | 175 |
| `tests/c_abi_parity_fixes.c` | 191 |
| `tests/cancellation.cpp` | 32 |
| `tests/check.h` | 12 |
| `tests/contexts_scopes_combinators.cpp` | 213 |
| `tests/counters_state_handles.cpp` | 216 |
| `tests/dependencies.cpp` | 131 |
| `tests/evaluation.cpp` | 165 |
| `tests/hito5_core_extras.cpp` | 172 |
| `tests/hito6_subgraph_indirect.cpp` | 126 |
| `tests/hito7_trace_profile_archive.cpp` | 129 |
| `tests/hito8_debug_server.cpp` | 53 |
| `tests/identity.cpp` | 17 |
| `tests/invalidation_cache.cpp` | 160 |
| `tests/lifecycle.cpp` | 68 |
| `tests/offsets.cpp` | 117 |
| `tests/pages.cpp` | 48 |
| `tests/parity_7934bf0.cpp` | 133 |
| `tests/ranges.cpp` | 40 |
| `tests/reservations.cpp` | 36 |
| `tests/subgraphs.cpp` | 44 |
| `tests/tracing_tree_debug.cpp` | 145 |
| `tests/updates.cpp` | 111 |
| `tests/verify.py` | 25 |

## Folder tree

```text
AtomicGraph/
├── CMakeLists.txt
├── README.md
├── NATIVE-MAP.md
├── include/atomicgraph/atg_c.h
├── src/
│   ├── c_abi/  (atg_c_internal.h, atg_c_{graph,subgraph,attr,eval,trace}.cpp)
│   ├── attributes/  cache/  debug/  evaluation/  identity/
│   ├── invalidation/  offsets/  pages/  rules/  storage/
│   └── subgraphs/  tracing/  tree/
├── bindings/swift/
├── tests/
└── probes/
```

## Limits of what was verified

Verified on:
- **macOS arm64** (Apple Clang): Debug, ASan, UBSan and Release (`-O3`), with **29/29 CTest** in each configuration and **10/10 Swift tests**.
- **Windows ARM64 VM** (Parallels on Mac mini M1; Clang 21.1.6, MSVC 19.51, Swift 6.4.1): Debug, Release, Clang UBSan (`/MT`), and MSVC ASan, with **25/25 CTest** in each configuration (the suite at that time; the 4 newer targets have not been run on Windows) and **10/10 Swift tests**.

The C ABI is in `include/atomicgraph/atg_c.h`. Multithreading and Swift `Comparison`/reflection remain outside the current scope.
