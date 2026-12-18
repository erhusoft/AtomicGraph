# GraphView Studio (example)

GraphView Studio is a macOS AppKit application built on AtomicGraph through its Swift adapter
([`bindings/swift`](../../bindings/swift)). It explores graphs, maps Swift source folders into call graphs and
designs screen flows. Its view state lives in AtomicGraph attributes and rules, so it doubles as a working
example of the engine in a real application: the rule counters (⌥⌘D) show what is recomputed after each change,
and the bottom bar shows live engine counters.

## Requirements

- macOS 15 or later.
- Xcode with a Swift 6 toolchain, and CMake to build the engine (`brew install cmake`).
- Internet access the first time, to resolve `swift-syntax` and `IndexStoreDB`.

## Build and run

From the repository root, build the engine first: the Swift adapter links `build-release/libatg.a`.

```sh
cmake -S . -B build-release -DCMAKE_BUILD_TYPE=Release
cmake --build build-release -j 4
```

Then run the app:

```sh
cd example/GraphViewStudio
swift run -c release "GraphView Studio"
```

The welcome window lets you map a Swift folder, open a saved `.json` map or start an empty one.

## Sample maps

| Map | Contents |
|---|---|
| [`Samples/TaskFlow/taskflow.json`](Samples/TaskFlow/taskflow.json) | 384 nodes and 565 links generated from the sample app in [`Samples/TaskFlow/Sources`](Samples/TaskFlow/Sources), grouped in 13 modules |
| [`Samples/stress-10k.json`](Samples/stress-10k.json) | 10,020 nodes and 16,700 links, to try the engine and the renderer under load |

Open one from the welcome window (**Open Existing Map…**), or pass its path when launching:

```sh
swift run -c release "GraphView Studio" Samples/TaskFlow/taskflow.json
```

To regenerate the TaskFlow map, choose **Map Swift Code…** and select `Samples/TaskFlow`.

## What to try

- Switch between the Global, Local, Groups, 3D, History, Memory, Tree and Flow views.
- Search nodes (⌘F), hide and show modules, and select a node to see its details and relationships.
- Open the rule counters (⌥⌘D) and watch which rules run when you search, filter or select.
- In Flow, design screens, triggers and action chains, and run them in the Simulator.

Flow designs and prefabs are stored in UserDefaults, not in the map file.

## Package the app

[`Packaging/make-app.sh`](Packaging/make-app.sh) builds in Release, draws the icon, assembles the bundle, signs it
ad hoc and zips it into `dist/`:

```sh
Packaging/make-app.sh                 # Apple Silicon and Intel
ARCH=native Packaging/make-app.sh     # this Mac's architecture only, faster
```

The ad hoc signature is for local use. macOS may block the first launch of a copy downloaded from elsewhere.
