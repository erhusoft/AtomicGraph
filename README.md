<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/atomicgraph-banner-dark.jpg">
    <source media="(prefers-color-scheme: light)" srcset="assets/atomicgraph-banner-light.png">
    <img alt="AtomicGraph" src="assets/atomicgraph-banner-light.png" width="600">
  </picture>
</p>

# AtomicGraph

[![License: Apache 2.0](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](LICENSE)

Independent C++20 reactive engine with a **pure C ABI** (`include/atomicgraph/atg_c.h`) and a **Swift adapter** (`bindings/swift/`, module `AtomicGraph`), designed for functional compatibility and interoperability with software that uses AttributeGraph-like behavior, and portable to any language with C FFI (Swift, Kotlin, Rust, Python, C#, etc.).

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
cmake -S . -B build-tsan -DATG_SANITIZER=thread -DCMAKE_BUILD_TYPE=RelWithDebInfo
cmake --build build-tsan -j 4
ctest --test-dir build-tsan --output-on-failure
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

Each graph is single-thread only. Independent graphs may live on different threads:
the page pool and the identity counters they share are synchronized.
There is no actor or scheduler.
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

**C ABI (`src/c_abi/`)**: `include/atomicgraph/atg_c.h` remains the only public header (ABI version 1.5). A type can be registered with `ATG_TYPE_FLAG_LAYOUT_PENDING`: until the adapter calls `atg_type_set_ready`, the engine compares it by bytes, as native does while the layout of a type is still being built. Building the layout and deciding when it is ready belong to the language adapter. A type registered with `ATG_TYPE_FLAG_PUBLISH_AFTER_FIRST_COMPARE` needs no call: its first comparison in each mode is bytewise and the later ones apply that mode. Inside a rule, `atg_eval_read_changed` reports whether a dependency changed and `atg_eval_any_inputs_changed` whether any input outside an excluded list did.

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
| `RuleContext.swift` | `RuleContext`, `AnyRuleContext`, change state of inputs |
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

## Functional interoperability

The maintained CTest suites and Swift adapter tests exercise graph identity, dependency tracking, evaluation, invalidation, value comparison, contexts, offsets, tracing and the public C ABI. They validate AtomicGraph's own documented behavior through synthetic scenarios.

The replay uses the callback order and main-thread read flags recovered from the macOS 15.8.3 recordings. It finishes with **0 missing events, 0 extra events and 0 replayer problems** in the 15 traces below. The three `navigation` traces also carry `invalidation_order_key` for each subgraph. It determines the order in which the engine invalidates those subgraphs. [Recording preprocessing](scripts/replay_context_order.py)

| Trace | Categories in exact order |
|---|---:|
| `animation-1..3` | 53/53 |
| `lazy-1..3` | 62/62 |
| `list-1..3` | 66/66 |
| `navigation-1..3` | 68/68 |
| `transition-1..3` | 65/65 |

Nine further traces exercise rule callbacks, nested subgraphs and teardown (`callbacks`, `nested` and `teardown`, three runs each), also with 0 missing events, 0 extra events and 0 replayer problems:

| Trace | Categories in exact order |
|---|---:|
| `callbacks-1..3` | 53/53 |
| `nested-1..3` | 59/59 |
| `teardown-1..3` | 65/65 |

The current comparison matches **1,473 of 1,473** category sequences. All 87 transactions with edge additions match, and all 87 with edge removals match when comparing both the reader and its input.

Three `stress` traces combine a 2,000-row lazy list, nested sheets, background work that returns to the main actor, an interrupted animation and a value larger than 256 bytes (about 1.85 million recorded events each). They finish with 0 missing events, 0 extra events and 0 replayer problems, and every edge addition and removal matches by reader and input:

| Trace | Categories in exact order |
|---|---:|
| `stress-1`, `stress-2` | 142/143 |
| `stress-3` | 143/143 |

The traces showed that an indirect frame brings its source up to date only once. If the source's own run dirties one of its inputs, the source stays dirty, and so does the indirect. Its readers do not run in that update (`tests/indirect_source_once.cpp`). In `stress-1` and `stress-2`, the remaining sequence cleans the same nodes in another order: rows created after other rows were removed are interleaved with the old rows in native traces. This order has not been reproduced.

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
the current suite contains 38 CTest targets (30 C++ suites, 6 C ABI tests and 2 nesting probes).
The final output line in each configuration is `100% tests passed out of 34`.

The suites use synthetic scenarios to test identity, graph updates, invalidation,
edge tracking, cache reuse, contexts, and indirect and offset attributes.
Cold chains of 30,000 rules, 10,000 indirects and 20,000 subgraphs are checked.
Graphs are also created, used and destroyed concurrently on eight threads.

## Files and lines

Counts exclude local probe material and generated build artifacts, which are
ignored by git.

| File | Lines |
|---|---:|
| `.gitignore` | 12 |
| `CMakeLists.txt` | 102 |
| `LICENSE` | 202 |
| `NATIVE-MAP.md` | 15 |
| `README.md` | 426 |
| `bindings/swift/Package.swift` | 50 |
| `bindings/swift/Sources/AtomicGraph/Attribute.swift` | 220 |
| `bindings/swift/Sources/AtomicGraph/Graph.swift` | 350 |
| `bindings/swift/Sources/AtomicGraph/GraphContext.swift` | 92 |
| `bindings/swift/Sources/AtomicGraph/IndirectAndOffset.swift` | 199 |
| `bindings/swift/Sources/AtomicGraph/Rule.swift` | 380 |
| `bindings/swift/Sources/AtomicGraph/RuleContext.swift` | 128 |
| `bindings/swift/Sources/AtomicGraph/Subgraph.swift` | 202 |
| `bindings/swift/Sources/AtomicGraph/Trace.swift` | 59 |
| `bindings/swift/Sources/AtomicGraph/TypeBridge.swift` | 118 |
| `bindings/swift/Sources/CAtomicGraph/include/CAtomicGraph.h` | 6 |
| `bindings/swift/Sources/CAtomicGraph/module.modulemap` | 4 |
| `bindings/swift/Tests/AtomicGraphTests/Block1AdapterTests.swift` | 123 |
| `bindings/swift/Tests/AtomicGraphTests/Block2AdapterTests.swift` | 100 |
| `bindings/swift/Tests/AtomicGraphTests/Block3AdapterTests.swift` | 58 |
| `bindings/swift/Tests/AtomicGraphTests/Block4AdapterTests.swift` | 110 |
| `include/atomicgraph/atg_c.h` | 1092 |
| `src/attributes/any_attribute.h` | 111 |
| `src/attributes/attribute.h` | 146 |
| `src/attributes/edges.cpp` | 43 |
| `src/attributes/node.h` | 58 |
| `src/c_abi/atg_c_attr.cpp` | 401 |
| `src/c_abi/atg_c_eval.cpp` | 284 |
| `src/c_abi/atg_c_graph.cpp` | 254 |
| `src/c_abi/atg_c_internal.h` | 290 |
| `src/c_abi/atg_c_subgraph.cpp` | 189 |
| `src/c_abi/atg_c_trace.cpp` | 338 |
| `src/cache/access.h` | 38 |
| `src/cache/collection.cpp` | 94 |
| `src/cache/node_cache.h` | 137 |
| `src/debug/description.cpp` | 156 |
| `src/debug/description.h` | 25 |
| `src/debug/server.cpp` | 228 |
| `src/debug/server.h` | 37 |
| `src/debug/verify.cpp` | 91 |
| `src/evaluation/update.cpp` | 264 |
| `src/identity/id.h` | 49 |
| `src/invalidation/invalidate.cpp` | 157 |
| `src/invalidation/values.cpp` | 32 |
| `src/offsets/access.h` | 68 |
| `src/offsets/changes.cpp` | 24 |
| `src/offsets/detach.cpp` | 30 |
| `src/offsets/views.cpp` | 88 |
| `src/pages/pool.h` | 37 |
| `src/pages/zone.h` | 127 |
| `src/rules/combinators.h` | 86 |
| `src/rules/context.h` | 129 |
| `src/rules/task.h` | 73 |
| `src/storage/node_table.h` | 117 |
| `src/subgraphs/context.cpp` | 63 |
| `src/subgraphs/context.h` | 72 |
| `src/subgraphs/flags.cpp` | 47 |
| `src/subgraphs/graph.cpp` | 331 |
| `src/subgraphs/graph.h` | 728 |
| `src/subgraphs/scope.h` | 63 |
| `src/subgraphs/subgraph.cpp` | 160 |
| `src/subgraphs/subgraph.h` | 57 |
| `src/subgraphs/traversal.cpp` | 65 |
| `src/tracing/trace.cpp` | 191 |
| `src/tracing/trace.h` | 155 |
| `src/tree/tree.cpp` | 81 |
| `src/tree/tree.h` | 48 |
| `tests/base.cpp` | 7 |
| `tests/bench.cpp` | 191 |
| `tests/c_abi_adapter_support.c` | 114 |
| `tests/c_abi_block1.c` | 614 |
| `tests/c_abi_block2.c` | 283 |
| `tests/c_abi_block3.c` | 189 |
| `tests/c_abi_cold_layout.c` | 63 |
| `tests/c_abi_parity_fixes.c` | 191 |
| `tests/cancellation.cpp` | 32 |
| `tests/check.h` | 12 |
| `tests/concurrent_graphs.cpp` | 29 |
| `tests/contexts_scopes_combinators.cpp` | 213 |
| `tests/counters_state_handles.cpp` | 216 |
| `tests/dependencies.cpp` | 130 |
| `tests/evaluation.cpp` | 165 |
| `tests/falling_owner_frames.cpp` | 40 |
| `tests/falling_owner_reads.cpp` | 106 |
| `tests/hito5_core_extras.cpp` | 172 |
| `tests/hito6_subgraph_indirect.cpp` | 126 |
| `tests/hito7_trace_profile_archive.cpp` | 131 |
| `tests/hito8_debug_server.cpp` | 85 |
| `tests/identity.cpp` | 17 |
| `tests/invalid_owner_dirty.cpp` | 31 |
| `tests/invalidation_cache.cpp` | 159 |
| `tests/invalidation_order.cpp` | 56 |
| `tests/lifecycle.cpp` | 138 |
| `tests/native_nesting_probe.cpp` | 72 |
| `tests/offsets.cpp` | 116 |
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
```

## Limits of what was verified

Verified on:
- **macOS arm64** (Apple Clang): Debug, ASan, UBSan, ThreadSanitizer and Release (`-O3`), with **34/34 CTest** in each configuration and **16/16 Swift tests**.
- **Windows ARM64 VM** (Parallels on Mac mini M1; Clang 21.1.6, MSVC 19.51, Swift 6.4.1): Debug, Release, Clang UBSan (`/MT`), and MSVC ASan, with **25/25 CTest** in each configuration (the suite at that time; the 9 newer targets and the current Swift adapter have not been run on Windows) and **10/10 Swift tests**.

The C ABI is in `include/atomicgraph/atg_c.h`. Sharing one graph between threads and Swift `Comparison`/reflection remain outside the current scope.

## Legal & Trademarks

AtomicGraph is an independent open-source implementation designed for functional compatibility, interoperability, and cross-platform portability. It is not affiliated with, endorsed by, or sponsored by Apple Inc.

"Apple" and "AttributeGraph" are trademarks of Apple Inc., registered in the U.S. and other countries.
