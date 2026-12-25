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
a 16-bit graph tag and a 16-bit generation. A slot that exhausts its generations is
retired. Once 65,535 graphs have been created, a new one takes the tag of one that has
ended and begins with a generation that the graphs before it did not get to, so a stale
handle never names its replacement. At most 65,535 graphs can be alive at the same time.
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

A rule that needs itself through others is not an error while there is a value
to go on with: the one it already had, the output that it has given in this
run, or the first value that its C descriptor or its Swift type has for this.
Without any, the rule runs again inside its own run, and the third time it is
an error. Each cycle is told once in the error output; `ATG_PRINT_CYCLES=0`
silences it and `ATG_TRAP_CYCLES=1` makes every cycle an error. A rule that
reads itself directly, and a view that follows itself, always are.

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
whole value but compares the declared range.
An offset or an indirect keeps no value: it shows that of its source where it is,
so what the source lets go of does not live on for it. In the C ABI and in Swift
an offset may show a part with references. It is compared as the whole compares
that part of its own value (`ATG_COMPARE_AS_WHOLE`, `equal_in_range`): what is all
in the part by its own `==`, and a piece of something larger by its bytes.
In Swift `attribute[keyPath:]` is such an offset for a stored property, and a rule
for any other.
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

### Introspection, tracing, and explicit dependency APIs

- **Native-schema trace table (`TraceTable`):** `Graph::setTraceTable` / `Graph::hasTraceTable` (`src/tracing/trace.h`) and C ABI `atg_graph_set_trace_table` (`atg_trace_table_t` in `include/atomicgraph/atg_c.h`) install a versioned callback table mirroring the native slot layout (node/indirect lifecycle, edge options `traceInputUnprefetched`/`traceInputAlwaysEnabled`, edge pending, dirty/pending gating, node/value/subgraph/graph update spans, cross-context invalidation spans, profile marks, deadlines, and named events). Slots fire independently of `addTrace` listeners when non-null.
- **Breadth-first dependency search (`breadthFirstSearch`):** `Graph::breadthFirstSearch(start, options, predicate)` walks dependency edges in breadth order using `GraphSearchOptions` (`searchInputs`, `searchOutputs`, `traverseGraphContexts`). Only attributes with a value of their own are visited: what an offset is a part of goes in its place, and an indirect takes its turn without being visited, with what it follows as its input and who reads it as its outputs. The C ABI exposes the same traversal through `atg_graph_breadth_first_search`.
- **Graph/dict v2 JSON description (`graphDictDescription`):** `Graph::graphDictDescription(includeValues)` serializes the graph in the version-2 `graph/dict` JSON schema (`version`, global `counters`, and `graphs` entries with detailed `counters`, `types`, `nodes` with optional `value`, `edges`, `subgraphs`, and `transaction_count`/`update_count`/`change_count`). Use `atg_graph_copy_dict_description` from C. The TCP debug server serves `GRAPH/DICT <token>` through `atg_debug_server_poll_graph` with stored values omitted.
- **C ABI deadline and introspection:** The 11 wrappers cover deadline set/get/check and conditional cancellation, current-attribute modification, update suspension, main-thread handlers, attribute owner graph and subgraph, attribute reservation/flags/version, and breadth-first traversal. See [the C ABI declarations](include/atomicgraph/atg_c.h) and [the introspection suite](tests/c_abi_introspection.c).
- **External current-attribute scope (`withUpdate`):** `Graph::withUpdate(id, fn)` and C ABI `atg_attr_with_update(graph, attr, cb, user_ctx)` run a callback with `attr` installed as the active current attribute outside its own evaluation (`AnyRuleContext.update`). Dynamic reads recorded under `withUpdate` survive one subsequent evaluation before pruning.
- **Order in which things go:** the values of a subgraph that ends go from the last one that was made to the first one, and in each page those of the attributes with flags before the others. What an observer keeps goes right after it is called, and when one is removed the last one takes its turn. When a whole graph ends, each subgraph goes by itself, without its children: its observers are called and its values released while the next ones are still valid. With another graph that shares the storage they go from the last one to the first one instead, all of them invalid from the start.
- **Values that a rule gives before it ends:** `atg_eval_set_output`, `StatefulRule.value` and `Context::give` change the attribute at once, as many times as they are used. Each value is compared with the one there is: if they are equal that one stays, and otherwise it goes and who reads the attribute has to run, even if the rule goes back later to the value it had. A rule that gives nothing keeps what there was, and nothing is compared.
- **The order of a pass (ABI 1.14):** `updateSubgraph` and `forEach` go over the attributes of a subgraph in the same order: newer pages first, and in each page the last one that got its flags first. Changing some flags for others keeps the place, and losing them all gives it up. A pass takes note of what has the flags and is not up to date when the turn of the subgraph comes, and runs all of that, also what loses its flags meanwhile; what is flagged, made or dirtied by those rules waits for another round. The page of an attribute depends on how much its rule takes: the Swift binding tells it, and in C it is in `body_size` and `body_alignment` of `atg_rule_desc_t`.
- **Who holds a subgraph (ABI 1.13):** in Swift a subgraph goes on while somebody has a handle to it: when the last one goes, wherever it was come by, the subgraph ends as with `invalidate()`. A parent does not hold its children, and a pass holds those that wait for their turn in it, if somebody else did. So `Subgraph(graph: graph).apply { ... }` is good for what is done inside, and what is made there ends right after. An optimized build may let go of a local variable after its last use, so a subgraph that has to go on belongs in an object, or in `withExtendedLifetime`. In C and C++ a subgraph goes on until it is invalidated, unless somebody holds it with `atg_subgraph_retain` (`Graph::hold`): then it ends when all of them have given it up with `atg_subgraph_release` (`Graph::letGo`). The root of a graph goes on with the graph. A graph that is let go ends as with `invalidate()` too: those who observe its subgraphs are told, and can still read.
- **Whose an attribute is (ABI 1.12):** graphs that share their storage share their attributes and subgraphs too, and each of these belongs to one of them: that of the subgraph it was made in. In Swift, `Attribute.graph` and `Attribute.subgraph` tell of that one whichever way the handle was come by and whatever is current, and two handles are equal if they stand for the same thing, through any of the graphs. In C, `atg_attr_get_owner_subgraph` and `atg_subgraph_get_context_id` tell the same. The source of an indirect given a part of a value is the attribute with the whole value.
- **What is done outside of a running rule (ABI 1.11):** `atg_attr_with_evaluation` is `atg_attr_with_update` with a context to read, ask and cancel with, and `update(body:)` is its Swift form, in `AnyRuleContext` and `RuleContext`. `atg_graph_cancel_update` and `Graph.cancelUpdate()` cancel every update under way in the thread, the ones that are left aside or wait for the main thread too; in an update callback they do nothing, and with nothing under way they are an error. A rule can ask for a pass of a subgraph, which is an update of its own and gives the rule no inputs. `Graph.withMainThreadHandler(_:do:)` is the Swift form of `atg_graph_with_main_thread_handler`.
- **Loops of subgraphs:** a subgraph can be a child of itself or of one of its descendants; passes, visits and endings go around once. Adding one that has ended does nothing, one that has ended has no parents, and what is added to one that is ending goes with it.
- **Description options (`DescriptionOptions`):** `Graph::description(DescriptionOptions)` supports `includeValues` and `truncationLimit`, with custom formatting via `Graph::setDescriptionValueFormatter`. The C ABI exposes this through `atg_graph_copy_description_ex(graph, include_values, truncation_limit, out_str)`.
- **Profile spans:** `Graph::beginProfileEvent(label)` and `Graph::endProfileEvent()` record timed `ProfileSpan` entries in `ProfileSnapshot::spans` alongside `ProfileMark` entries (`atg_profile_begin_event` / `atg_profile_end_event` in the C ABI).
- **Live trace recorder:** `Graph::startTracing(path, mask)`, `stopTracing()`, `syncTracing()`, `resetTracing()`, `isTracingActive()`, `tracingPath()`, and `traceEventEnabled(kind)` continuously buffer and flush `.ag-trace` files (`atg_trace_start`, `atg_trace_stop`, `atg_trace_sync`, `atg_trace_reset`, `atg_trace_is_active`, `atg_trace_copy_path`, and `atg_trace_event_enabled` in the C ABI).
- **Context callbacks:** a graph and those that share its storage (`Graph::makeSharedContext`, `Graph(shared:)`) are each a `GraphContext`. The invalidation callback of one is told of the first change that comes from another, and of no other until something is read from outside of any update. The update callback runs once per `setNeedsUpdate`, before the next read of a rule or pass of a subgraph; what it invalidates goes later, as in an update. A context ends without the others, and the last one takes the graph with it. `atg_graph_get_context` (ABI 1.8) gives the context that a graph has from the start.
- **Context callback ordering (`clearUpdateCallbackOrderKey`):** `GraphContext::setUpdateCallbackOrderKey(key)` orders pending update callbacks across shared contexts during drain; `GraphContext::clearUpdateCallbackOrderKey()` resets a context back to creation order.
- **Explicit input registration (`atg_attr_add_input`):** `atg_attr_add_input(graph, consumer, source, always)` exposes `Graph::addInput` across the C ABI. Each call adds one more input, apart from the others with the same source, and the last one goes first. A rule that reads the source uses the first one that is not `always`, or gets one of its own. After each evaluation the unread ones go, while `always` ones survive pruning.
- **Rules that need the main thread:** a rule says in which threads it can run: `static var flags` in Swift (`.mainThread` by default, `.asyncThread`, or none) and `threads` in `atg_rule_desc_t` since ABI 1.10. `atg_graph_with_main_thread_handler` asks its handler once for each read, when the first rule that needs the main thread is about to run, and only then; `ATG_COUNTER_MAIN_THREAD_UPDATES` counts those reads and those requests.
- **Main-thread reference tracking (`ValueState::mainRef`, `inputOptionsSyncMainRef`):** `ValueState` exposes `mainThread`, `mainRef`, and `requiresMainThread` alongside `dirty`, `pending`, `updating` (its rule is running, or waits for what it reads), `valueExists`, and `selfModified` (it was invalidated by hand, or its body changed, and it is not up to date since). Non-POD rules inherit `mainRef` from main-thread producers, unless their value is declared as good in any thread; reading a `mainRef` source with `ValueOptions::inputOptionsSyncMainRef` marks the reader `requiresMainThread` and sets `ChangedValueFlags::requiresMainThread`.

## Source layout by responsibility

Each layer is split so that one file owns one concern. No public signature
changed when the files were split.

**C++ engine (`src/`)**

| File | Responsibility |
|---|---|
| `subgraphs/graph.h` / `graph.cpp` | `Graph` class: construction, contexts, node access, counters, observers, cancellation, `breadthFirstSearch`, `withUpdate`, `mutateBody`, `validate` |
| `subgraphs/subgraph.h` / `subgraph.cpp` | `Subgraph` data, `SubgraphLease`, current-subgraph scope, creation, DAG edges, parent/child/ancestor queries |
| `subgraphs/context.*`, `flags.cpp`, `traversal.cpp`, `scope.h` | `GraphContext` (including callback order keys `setUpdateCallbackOrderKey`/`clearUpdateCallbackOrderKey`), flag summaries, update traversal, scopes |

**C ABI (`src/c_abi/`)**: `include/atomicgraph/atg_c.h` remains the only public header (ABI version 1.14). A type can say with `equal_in_mode` whether two of its values are as good as each other in each comparison mode; without it, the engine uses `equal` or the bytes, as the mode says. A type can be registered with `ATG_TYPE_FLAG_LAYOUT_PENDING`: until the adapter calls `atg_type_set_ready`, the engine compares it by bytes, as native does while the layout of a type is still being built. Building the layout and deciding when it is ready belong to the language adapter. A type registered with `ATG_TYPE_FLAG_PUBLISH_AFTER_FIRST_COMPARE` needs no call: its first comparison in each mode is bytewise and the later ones apply that mode. Inside a rule, `atg_eval_read_changed` reports whether a dependency changed and `atg_eval_any_inputs_changed` whether any input outside an excluded list did. `atg_attr_get_rule_ctx` gives an adapter the context of the rule of a living attribute, so it needs no table of its own.

| File | Responsibility |
|---|---|
| `atg_c_internal.h` | Private: error translation, `TypeRecord`, `CValue`, handle structs and shared helpers |
| `atg_c_graph.cpp` | ABI version, graph lifecycle, type registration, shared contexts, counters, deferred invalidation |
| `atg_c_subgraph.cpp` | Subgraph lifecycle, DAG edges, observers, dirty/update queries |
| `atg_c_attr.cpp` | Input/indirect/offset/weak attributes, explicit `atg_attr_add_input`, `atg_attr_with_update`, values, flags, cached reads |
| `atg_c_eval.cpp` | Rule and resumable-rule creation, evaluation context (`atg_eval_*`), cancellation |
| `atg_c_trace.cpp` | Tracing listeners, native `atg_trace_table_t`, live trace recorder, profiling & spans, tree recording, description/archive/search, debug server |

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
| `ContentEquality.swift` | Whether two values are as good as each other, by what their type is made of and the comparison mode. The first values of a type in a program go by their bytes, as in native while it describes the type; `ATG_ASYNC_LAYOUTS=0` in the environment avoids it, as `AG_ASYNC_LAYOUTS=0` does there |

Attribute, weak attribute, indirect and subgraph handles do not keep their `Graph` alive: keep a strong reference to the `Graph` (or to a `Graph(shared:)` view) for as long as its handles are used. Releasing a graph ends the subgraphs made through it, also when others share its storage: they do not keep it alive, whichever was the first one, and its handles resolve to one of them. Once every graph sharing the storage is released, a `WeakAttribute` returns `nil`, a `Subgraph` is not valid, and any other use of a handle stops the program. A `GraphContext` keeps the underlying C graph alive, not the `Graph` object. A `Graph(shared:)` is one of them from when it is made, used or not, so it goes on when the others are invalidated; making one from a graph that has been invalidated stops the program.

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
The lifecycle extensions passed 8/8 in all three configurations.
The current suite contains 75 CTest targets (57 C++ suites, 16 C ABI tests and 2 nesting probes).
Debug, Release, ThreadSanitizer, and ASan with UBSan each passed 75/75 tests.

The suites use synthetic scenarios to test identity, graph updates, invalidation,
edge tracking, cache reuse, contexts, and indirect and offset attributes.
Cold chains of 30,000 rules, 10,000 indirects and 20,000 subgraphs are checked.
Graphs are also created, used and destroyed concurrently on eight threads.

## Files and lines

Counts exclude local material and generated build artifacts, which are
ignored by git, and the images in `assets/`.

| File | Lines |
|---|---:|
| `.gitignore` | 12 |
| `CMakeLists.txt` | 170 |
| `LICENSE` | 202 |
| `README.md` | 499 |
| `bindings/swift/Package.swift` | 50 |
| `bindings/swift/Sources/AtomicGraph/Attribute.swift` | 231 |
| `bindings/swift/Sources/AtomicGraph/ContentEquality.swift` | 732 |
| `bindings/swift/Sources/AtomicGraph/Graph.swift` | 553 |
| `bindings/swift/Sources/AtomicGraph/GraphContext.swift` | 122 |
| `bindings/swift/Sources/AtomicGraph/IndirectAndOffset.swift` | 211 |
| `bindings/swift/Sources/AtomicGraph/Rule.swift` | 554 |
| `bindings/swift/Sources/AtomicGraph/RuleContext.swift` | 147 |
| `bindings/swift/Sources/AtomicGraph/Subgraph.swift` | 230 |
| `bindings/swift/Sources/AtomicGraph/Trace.swift` | 59 |
| `bindings/swift/Sources/AtomicGraph/TypeBridge.swift` | 172 |
| `bindings/swift/Sources/CAtomicGraph/include/CAtomicGraph.h` | 6 |
| `bindings/swift/Sources/CAtomicGraph/module.modulemap` | 4 |
| `bindings/swift/Tests/AtomicGraphTests/Block1AdapterTests.swift` | 123 |
| `bindings/swift/Tests/AtomicGraphTests/Block2AdapterTests.swift` | 123 |
| `bindings/swift/Tests/AtomicGraphTests/Block3AdapterTests.swift` | 58 |
| `bindings/swift/Tests/AtomicGraphTests/Block4AdapterTests.swift` | 110 |
| `bindings/swift/Tests/AtomicGraphTests/ContentEqualityTests.swift` | 399 |
| `bindings/swift/Tests/AtomicGraphTests/CycleTests.swift` | 68 |
| `bindings/swift/Tests/AtomicGraphTests/GivenValueTests.swift` | 84 |
| `bindings/swift/Tests/AtomicGraphTests/GraphLifetimeTests.swift` | 136 |
| `bindings/swift/Tests/AtomicGraphTests/InputValueTests.swift` | 104 |
| `bindings/swift/Tests/AtomicGraphTests/LetGoTests.swift` | 87 |
| `bindings/swift/Tests/AtomicGraphTests/PartTests.swift` | 111 |
| `bindings/swift/Tests/AtomicGraphTests/RuleFlagsTests.swift` | 62 |
| `bindings/swift/Tests/AtomicGraphTests/SharedGraphTests.swift` | 195 |
| `bindings/swift/Tests/AtomicGraphTests/UpdateLeftAsideTests.swift` | 165 |
| `include/atomicgraph/atg_c.h` | 1472 |
| `src/attributes/any_attribute.h` | 111 |
| `src/attributes/attribute.h` | 159 |
| `src/attributes/edges.cpp` | 145 |
| `src/attributes/node.h` | 188 |
| `src/c_abi/atg_c_attr.cpp` | 482 |
| `src/c_abi/atg_c_eval.cpp` | 350 |
| `src/c_abi/atg_c_graph.cpp` | 437 |
| `src/c_abi/atg_c_internal.h` | 479 |
| `src/c_abi/atg_c_subgraph.cpp` | 227 |
| `src/c_abi/atg_c_trace.cpp` | 592 |
| `src/cache/access.h` | 41 |
| `src/cache/collection.cpp` | 140 |
| `src/cache/node_cache.h` | 137 |
| `src/debug/description.cpp` | 256 |
| `src/debug/description.h` | 34 |
| `src/debug/server.cpp` | 310 |
| `src/debug/server.h` | 41 |
| `src/debug/verify.cpp` | 118 |
| `src/evaluation/update.cpp` | 533 |
| `src/identity/graph_tag.h` | 58 |
| `src/identity/id.h` | 40 |
| `src/invalidation/invalidate.cpp` | 239 |
| `src/invalidation/values.cpp` | 45 |
| `src/offsets/access.h` | 75 |
| `src/offsets/changes.cpp` | 49 |
| `src/offsets/detach.cpp` | 32 |
| `src/offsets/views.cpp` | 223 |
| `src/pages/pool.h` | 125 |
| `src/pages/zone.h` | 134 |
| `src/rules/combinators.h` | 86 |
| `src/rules/context.h` | 153 |
| `src/rules/task.h` | 74 |
| `src/storage/node_table.h` | 129 |
| `src/subgraphs/context.cpp` | 63 |
| `src/subgraphs/context.h` | 83 |
| `src/subgraphs/flags.cpp` | 51 |
| `src/subgraphs/graph.cpp` | 427 |
| `src/subgraphs/graph.h` | 1067 |
| `src/subgraphs/scope.h` | 63 |
| `src/subgraphs/subgraph.cpp` | 163 |
| `src/subgraphs/subgraph.h` | 76 |
| `src/subgraphs/traversal.cpp` | 103 |
| `src/tracing/trace.cpp` | 261 |
| `src/tracing/trace.h` | 229 |
| `src/tree/tree.cpp` | 81 |
| `src/tree/tree.h` | 48 |
| `tests/attribute_table.cpp` | 79 |
| `tests/base.cpp` | 7 |
| `tests/bench.cpp` | 191 |
| `tests/c_abi_adapter_support.c` | 162 |
| `tests/c_abi_batch_b.c` | 230 |
| `tests/c_abi_block1.c` | 614 |
| `tests/c_abi_block2.c` | 301 |
| `tests/c_abi_block3.c` | 189 |
| `tests/c_abi_cold_layout.c` | 63 |
| `tests/c_abi_cycles.c` | 101 |
| `tests/c_abi_given_values.c` | 95 |
| `tests/c_abi_input_value.c` | 80 |
| `tests/c_abi_introspection.c` | 245 |
| `tests/c_abi_let_go.c` | 77 |
| `tests/c_abi_native_trace.c` | 115 |
| `tests/c_abi_parity_fixes.c` | 191 |
| `tests/c_abi_rule_threads.c` | 111 |
| `tests/c_abi_updates_left_aside.c` | 121 |
| `tests/c_abi_validity.c` | 45 |
| `tests/cancellation.cpp` | 102 |
| `tests/check.h` | 12 |
| `tests/compute_parity.cpp` | 596 |
| `tests/concurrent_graphs.cpp` | 29 |
| `tests/context_callbacks.cpp` | 370 |
| `tests/contexts_scopes_combinators.cpp` | 240 |
| `tests/counters_state_handles.cpp` | 254 |
| `tests/cross_context_invalidation.cpp` | 304 |
| `tests/cycles.cpp` | 123 |
| `tests/dependencies.cpp` | 201 |
| `tests/dirty_walk_stop.cpp` | 69 |
| `tests/disconnect_order.cpp` | 68 |
| `tests/evaluation.cpp` | 173 |
| `tests/falling_owner_frames.cpp` | 40 |
| `tests/falling_owner_reads.cpp` | 106 |
| `tests/given_values.cpp` | 135 |
| `tests/graph_dict_v2.cpp` | 50 |
| `tests/hito5_core_extras.cpp` | 174 |
| `tests/hito6_subgraph_indirect.cpp` | 126 |
| `tests/hito7_trace_profile_archive.cpp` | 131 |
| `tests/hito8_debug_server.cpp` | 121 |
| `tests/identity.cpp` | 17 |
| `tests/indirect_source_once.cpp` | 62 |
| `tests/input_reads.cpp` | 205 |
| `tests/input_runs.cpp` | 62 |
| `tests/invalid_owner_dirty.cpp` | 31 |
| `tests/invalidate_all.cpp` | 104 |
| `tests/invalidation_cache.cpp` | 159 |
| `tests/invalidation_order.cpp` | 56 |
| `tests/late_reader.cpp` | 38 |
| `tests/let_go.cpp` | 152 |
| `tests/lifecycle.cpp` | 170 |
| `tests/lost_sources.cpp` | 198 |
| `tests/main_ref_sync.cpp` | 218 |
| `tests/main_thread_handler.cpp` | 223 |
| `tests/many_graphs.cpp` | 92 |
| `tests/native_nesting_probe.cpp` | 72 |
| `tests/native_trace_table.cpp` | 414 |
| `tests/offsets.cpp` | 116 |
| `tests/output_slots.cpp` | 96 |
| `tests/page_cursor.cpp` | 101 |
| `tests/pages.cpp` | 48 |
| `tests/parity_7934bf0.cpp` | 133 |
| `tests/pass_order.cpp` | 141 |
| `tests/ranges.cpp` | 40 |
| `tests/release_order.cpp` | 160 |
| `tests/reservations.cpp` | 42 |
| `tests/search_order.cpp` | 112 |
| `tests/shown_parts.cpp` | 321 |
| `tests/subgraph_loops.cpp` | 152 |
| `tests/subgraphs.cpp` | 46 |
| `tests/suspended_update.cpp` | 161 |
| `tests/tracing_tree_debug.cpp` | 145 |
| `tests/update_introspection.cpp` | 143 |
| `tests/updates.cpp` | 142 |
| `tests/updates_left_aside.cpp` | 266 |
| `tests/verify.py` | 25 |
| `tests/write_behind_views.cpp` | 111 |

## Folder tree

```text
AtomicGraph/
├── CMakeLists.txt
├── README.md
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
- **macOS arm64** (Apple Clang): Debug, Release (`-O3`), ThreadSanitizer, and ASan with UBSan, with **75/75 CTest** in each. **85/85 Swift tests** pass in debug builds and 84/85 in optimized ones, where two equal closures stored in an enum can be taken for different ones.
- **Windows ARM64 VM** (Parallels on Mac mini M1; Clang 21.1.6, MSVC 19.51, Swift 6.4.1): Debug, Release, Clang UBSan (`/MT`), and MSVC ASan, with **25/25 CTest** in each configuration (the 25-target snapshot) and **10/10 Swift tests**. That snapshot is earlier than v0.1.0, and Windows has not been tested since.

The C ABI is in `include/atomicgraph/atg_c.h`. Sharing one graph between threads and Swift `Comparison`/reflection remain outside the current scope.

## Legal & Trademarks

AtomicGraph is an independent open-source implementation designed for functional compatibility, interoperability, and cross-platform portability. It is not affiliated with, endorsed by, or sponsored by Apple Inc.

"Apple" and "AttributeGraph" are trademarks of Apple Inc., registered in the U.S. and other countries.
