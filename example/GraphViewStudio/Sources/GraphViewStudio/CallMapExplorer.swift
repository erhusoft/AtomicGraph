import AppKit
import AtomicGraph

// MARK: - Architecture & Call Graph Model

enum CallMapLayer: Int, CaseIterable {
    case publicAPI = 0
    case fastPathTLS = 1
    case updateEngine = 2
    case comparison = 3
    case storageSoA = 4
    case tracingDebug = 5

    var title: String {
        switch self {
        case .publicAPI: return "Public API"
        case .fastPathTLS: return "TLS Fast Path"
        case .updateEngine: return "Update & Propagation"
        case .comparison: return "Value Comparison"
        case .storageSoA: return "Storage & SoA"
        case .tracingDebug: return "Tracing & Debug"
        }
    }

    var color: NSColor {
        switch self {
        case .publicAPI: return .systemBlue
        case .fastPathTLS: return .systemTeal
        case .updateEngine: return .systemGreen
        case .comparison: return .systemOrange
        case .storageSoA: return .systemPurple
        case .tracingDebug: return .systemPink
        }
    }
}

enum CallMapMode: Int {
    case coreFlow = 0
    case fullFramework = 1
}

enum CallMapNodeStyle: Int {
    case cards = 0
    case symbols = 1
    /// The Canvas view: a short card with the symbol on the left and the name and type beside it.
    case compact = 2
}

struct CallMapNode: Equatable {
    let id: String
    let title: String
    let subtitle: String
    let layer: CallMapLayer
    let moduleName: String
    let filePath: String
    let perfBadge: String
    let summary: String
    var position: NSPoint
    let defaultPosition: NSPoint
    var colorOverride: NSColor? = nil
    var symbolOverride: String? = nil

    var color: NSColor { colorOverride ?? layer.color }

    var sfSymbolName: String {
        if let symbolOverride { return symbolOverride }
        let lower = (id + " " + title).lowercased()
        if lower.contains("resumable") { return "infinity" }
        if lower.contains("stackbudget") || lower.contains("stack_budget") { return "shield.lefthalf.filled" }
        if lower.contains("propagate") { return "arrow.triangle.branch" }
        if lower.contains("offset") || lower.contains("keypath") { return "scope" }
        if lower.contains("indirect") { return "arrow.triangle.turn.up.right.diamond.fill" }
        if lower.contains("weak") { return "link" }
        switch moduleName {
        case "Root": return "shippingbox.fill"
        case "Attribute", "Public API": return "cube.fill"
        case "Identity": return "tag.fill"
        case "Rule": return "function"
        case "Tracking", "TLS Fast Path": return "bolt.fill"
        case "Graph": return "point.3.connected.trianglepath.dotted"
        case "Update", "Update & Propagation": return "cpu.fill"
        case "Comparison", "Value Comparison": return "equal.circle.fill"
        case "Node": return "memorychip.fill"
        case "Storage", "Storage & SoA": return "cylinder.split.1x2.fill"
        case "Subgraph": return "square.stack.3d.up.fill"
        case "Tree": return "list.bullet.indent"
        case "Tracing", "Tracing & Debug": return "waveform.path.ecg"
        case "Debug": return "ladybug.fill"
        default: return "cube.fill"
        }
    }
}

struct CallMapEdge: Hashable {
    let from: String
    let to: String
    let label: String
    /// The card rows the edge joins in the Cards view; `nil` joins the whole node, as every other view draws it.
    var sourcePort: String? = nil
    var targetPort: String? = nil
}

enum CallMapSearch {
    static func matches(_ query: String, nodes: [CallMapNode]) -> Set<String> {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return [] }
        return Set(nodes.filter {
            $0.title.lowercased().contains(q)
                || $0.subtitle.lowercased().contains(q)
                || $0.filePath.lowercased().contains(q)
                || $0.layer.title.lowercased().contains(q)
        }.map(\.id))
    }
}

struct CallPathPreset {
    let id: String
    let title: String
    let focusNodeID: String?
    let highlightedNodes: Set<String>
    let caption: String
}

// MARK: - Real SwiftAttributeGraph Architecture Catalog

enum SwiftAttributeGraphCatalog {
    static func makeNodes() -> [CallMapNode] {
        // World coordinates: 6 generously spaced horizontal columns (layers)
        let colX: [CGFloat] = [70, 410, 750, 1090, 1430, 1770]
        func pt(_ col: Int, _ row: CGFloat) -> NSPoint {
            NSPoint(x: colX[col], y: 100 + row * 142)
        }

        let specs: [(String, String, String, CallMapLayer, String, String, String, NSPoint)] = [
            // Col 0: Public API
            ("attr_get", "Attribute.value (get)", "Apple public read", .publicAPI,
             "Sources/SwiftAttributeGraph/Attribute/Attribute+ValueAndFlags.swift",
             "~13.6 ns warm",
             "Primary read entry point for inputs and rules. Checks the lock-free TLS cache first; if the node is clean outside a rule, returns immediately with zero ARC traffic.",
             pt(0, 0.0)),
            ("attr_set", "Attribute.value (set)", "Apple public write", .publicAPI,
             "Sources/SwiftAttributeGraph/Attribute/Attribute+SetValue.swift",
             "O(1) + BFS",
             "Writes a new value to an input attribute. Compares bytes via ValuePolicy first; if equal, cuts off propagation completely without dirtying downstream rules.",
             pt(0, 1.1)),
            ("attr_init", "Attribute(Rule / value:)", "Node creation", .publicAPI,
             "Sources/SwiftAttributeGraph/Attribute/Attribute+AppleCreation.swift",
             "SoA alloc",
             "Creates an input or rule node in the current Subgraph, interns its type metadata, allocates its SoA slot in NodeTable, and notifies AGTrace.",
             pt(0, 2.2)),
            ("attr_keypath", "Attribute[keyPath:]", "Zero-copy offset projection", .publicAPI,
             "Sources/SwiftAttributeGraph/Attribute/Graph+OffsetAttribute.swift",
             "Zero-copy",
             "Projects a struct field via byte offset (including zero-offset single-field wrappers via readOffsetField). Downstream rules depend only on the projected field slice.",
             pt(0, 3.3)),
            ("indirect_attr", "IndirectAttribute", "Dynamic source redirect", .publicAPI,
             "Sources/SwiftAttributeGraph/Attribute/IndirectAttribute.swift",
             "O(1) rebind",
             "Models a stable handle that dynamically redirects to another Attribute via .source = newSource without recreating downstream consumers.",
             pt(0, 4.4)),
            ("subgraph_api", "Subgraph.apply / invalidate", "Scoped lifetime", .publicAPI,
             "Sources/SwiftAttributeGraph/Subgraph/Subgraph.swift",
             "O(k) teardown",
             "Binds current subgraph for node allocation during apply() and tears down owned nodes, child subgraphs, edges, observers, and WeakAttributes on invalidate().",
             pt(0, 5.5)),
            ("weak_attr", "WeakAttribute", "Safe weak handle", .publicAPI,
             "Sources/SwiftAttributeGraph/Identity/WeakAttribute.swift",
             "Generation check",
             "Checks slot generation against PageTable / NodeTable and automatically returns nil once the owning Subgraph has been invalidated.",
             pt(0, 6.6)),

            // Col 1: TLS Fast Path
            ("tls_cache", "ThreadGraphCache", "Lock-free TLS (POSIX / FLS)", .fastPathTLS,
             "Sources/SwiftAttributeGraph/Tracking/ThreadLocalGraph.swift",
             "Lock-free",
             "Epoch-validated thread-local cache mapping graphTag -> GraphStorage raw pointer via pthread_key_create (macOS) and FlsAlloc (Windows).",
             pt(1, 0.3)),
            ("fast_clean", "fastCleanBoxOutsideRule", "Zero-ARC warm read", .fastPathTLS,
             "Sources/SwiftAttributeGraph/Update/Graph+Update.swift",
             "13.6 ns / 0 ARC",
             "Hot path for reading a clean attribute outside any active Rule evaluation. Reads directly from NodeBox without retaining Graph or entering update frames.",
             pt(1, 1.6)),
            ("rule_read_raw", "beginRuleReadOnRaw", "Zero-ARC in-rule read", .fastPathTLS,
             "Sources/SwiftAttributeGraph/Update/Graph+Update.swift",
             "14.0 ns warm",
             "Hot path when one Rule reads another attribute: verifies freshness, records the dependency edge if needed, and returns the cached value without Graph ARC traffic.",
             pt(1, 2.9)),
            ("graph_registry", "GraphRegistry", "Tag -> Graph lookup", .fastPathTLS,
             "Sources/SwiftAttributeGraph/Identity/GraphRegistry.swift",
             "Cold fallback",
             "Process-wide registry mapping 16-bit graph tags to live GraphStorage instances on TLS cache misses or cross-thread lookups.",
             pt(1, 4.2)),

            // Col 2: Update & Propagation Engine
            ("graph_update", "Graph.update(_:)", "Cold / dirty pull driver", .updateEngine,
             "Sources/SwiftAttributeGraph/Update/Graph+Update.swift",
             "Iterative",
             "Drives evaluation whenever a node is dirty, pending, or uninitialized. Pushes an update frame and iterates without unbounded recursion.",
             pt(2, 0.0)),
            ("step_frame", "stepUpdateFrame", "448 B/frame Release", .updateEngine,
             "Sources/SwiftAttributeGraph/Update/Graph+Update.swift",
             "448 B/frame",
             "Compact frame-stepping loop (1.95x deeper cold stack than Apple native: 18,496 levels on 8 MB main thread). Separates setup/teardown out-of-line with @inline(never).",
             pt(2, 1.1)),
            ("begin_run", "beginNodeRun", "Out-of-line rule setup", .updateEngine,
             "Sources/SwiftAttributeGraph/Update/Graph+Update.swift",
             "@inline(never)",
             "Prepares active rule context, snapshots prior edge version counters into GraphStorage.oldValuesForEdges, and notifies AGTrace begin_update_attribute.",
             pt(2, 2.2)),
            ("finish_run", "finishNodeRun", "Commit / cut-off / prune", .updateEngine,
             "Sources/SwiftAttributeGraph/Update/Graph+Update.swift",
             "@inline(never)",
             "Compares newly produced rule output via ValuePolicy, bumps version or triggers equality cut-off, prunes unused edges, and fires end_update_attribute.",
             pt(2, 3.3)),
            ("propagate_dirty", "propagateDirty (BFS)", "Iterative dirty wave", .updateEngine,
             "Sources/SwiftAttributeGraph/Update/Graph+Propagation.swift",
             "Heap queue BFS",
             "Explicit-queue iterative BFS marking downstream consumers dirty/pending after a value change. Zero recursion — handles 100,000+ node fan-outs safely.",
             pt(2, 4.4)),
            ("register_dep", "registerDependency", "Dynamic edge wiring", .updateEngine,
             "Sources/SwiftAttributeGraph/Update/Graph+RegisterDependency.swift",
             "O(1) amortized",
             "Records producer -> consumer dependency edges during Rule execution and fires AGTrace add_edge when a new dependency is discovered.",
             pt(2, 5.5)),
            ("stack_budget", "Graph+StackBudget", "64 KB pre-overflow guard", .updateEngine,
             "Sources/SwiftAttributeGraph/Graph/Graph+StackBudget.swift",
             "64 KB guard",
             "Queries remaining thread stack headroom via pthread_get_stackaddr_np (macOS) to trap cleanly before SIGSEGV/SIGBUS on pathological deep cold chains.",
             pt(2, 6.6)),
            ("resumable_rule", "ResumableRule", "Heap-allocated 100k chain", .updateEngine,
             "Sources/SwiftAttributeGraph/Update/Graph+ResumableUpdate.swift",
             "100k+ depth",
             "Explicit heap state machine for arbitrarily deep cold dependency chains (verified to 100,000 levels in ~38.8 ms Release with zero call-stack growth).",
             pt(2, 7.7)),

            // Col 3: Value Comparison
            ("value_policy", "ValuePolicy", "Equality & cut-off policy", .comparison,
             "Sources/SwiftAttributeGraph/Comparison/ValuePolicy.swift",
             "Cut-off gate",
             "Chooses comparison strategy per type/mode (POD memcmp, Equatable, recursive field plan, or bitwise) to decide whether a write or rule output actually changed.",
             pt(3, 1.2)),
            ("comp_cache", "ComparisonLayoutCache", "2-slot MRU + plan cache", .comparison,
             "Sources/SwiftAttributeGraph/Comparison/ComparisonLayoutCache.swift",
             "Cached plans",
             "Caches compiled ComparisonPlan structures per Swift type metadata + ComparisonMode so repeated comparisons avoid reflection overhead.",
             pt(3, 2.6)),
            ("compare_values", "compareValues", "Field-level comparator", .comparison,
             "Sources/SwiftAttributeGraph/Comparison/CompareValues.swift",
             "Zero-alloc POD",
             "Executes the compiled ComparisonLayout / ComparisonPlan across struct fields, enums, optionals, and existential boxes; emits compare_failed to AGTrace when enabled.",
             pt(3, 4.0)),
            ("read_offset", "readOffsetField", "ARC-safe wrapper slice", .comparison,
             "Sources/SwiftAttributeGraph/Update/Graph+Update.swift",
             "ARC-safe",
             "Reads a typed sub-field at a byte offset from a parent attribute's value buffer, including zero-offset same-size single-field wrappers like TupleView.",
             pt(3, 5.4)),

            // Col 4: Storage & SoA
            ("graph_storage", "GraphStorage", "Shared graph state owner", .storageSoA,
             "Sources/SwiftAttributeGraph/Storage/GraphStorage.swift",
             "Shared core",
             "Holds NodeTable, SubgraphTable, PageTable, reusable scratch buffers (oldValuesForEdges), counters, and trace vector shared across Graph(shared:) contexts.",
             pt(4, 0.8)),
            ("node_table", "NodeTable (SoA)", "Contiguous node arrays", .storageSoA,
             "Sources/SwiftAttributeGraph/Storage/NodeTable.swift",
             "Cache-friendly",
             "Structure-of-Arrays storage for node flags, versions, boxes, input/output ranges, and subgraph owners. Linear memory layout powers 2x–25x gains at 100k scale.",
             pt(4, 2.2)),
            ("edge_table", "NodeTable+Edges", "O(1) swap-remove edges", .storageSoA,
             "Sources/SwiftAttributeGraph/Storage/NodeTable+Edges.swift",
             "O(1) remove",
             "Maintains bidirectional producer/consumer edge lists with reverse-index back-pointers so removing half of 100k edges stays strictly linear O(N).",
             pt(4, 3.6)),
            ("subgraph_table", "SubgraphTable", "Subgraph tree & observers", .storageSoA,
             "Sources/SwiftAttributeGraph/Subgraph/SubgraphTable.swift",
             "Iterative free",
             "Tracks parent/child subgraph hierarchy, owned node lists, invalidation observers, and deferred invalidation queues.",
             pt(4, 5.0)),
            ("page_table", "PageTable", "Slot ID & generation map", .storageSoA,
             "Sources/SwiftAttributeGraph/Subgraph/PageTable.swift",
             "O(1) lookup",
             "Maps raw 32-bit AttributeIDs to NodeTable indices with generation tracking so freed slots trap deterministically and WeakAttribute turns nil.",
             pt(4, 6.4)),

            // Col 5: Tracing & Debug
            ("ag_trace", "Graph.addTrace (AGTrace)", "41 C-ABI live hooks", .tracingDebug,
             "Sources/SwiftAttributeGraph/Tracing/Graph+Tracing.swift",
             "Zero-cost idle",
             "Dispatches 41 Apple-compatible @convention(c) callbacks (set_value, set_dirty, begin_update_attribute, add_edge, created_subgraph, invalidate_subgraph) only when !traces.isEmpty.",
             pt(5, 1.8)),
            ("trace_recorder", "TraceRecorder", "Built-in .ag-trace buffer", .tracingDebug,
             "Sources/SwiftAttributeGraph/Tracing/TraceRecorder.swift",
             "Apple options",
             "Implements Graph.startTracing / stopTracing / syncTracing / copyTracePath with prepare-snapshot replay.",
             pt(5, 3.4)),
            ("graph_desc", "AGGraphDescription (DOT)", "GraphViz export", .tracingDebug,
             "Sources/SwiftAttributeGraph/Debug/Graph+Description.swift",
             "graph/dot",
             "Serializes the live graph's nodes, edges, flags, and subgraph ownership into GraphViz DOT or textual summaries.",
             pt(5, 5.0)),
        ]

        return specs.map {
            CallMapNode(
                id: $0.0,
                title: $0.1,
                subtitle: $0.2,
                layer: $0.3,
                moduleName: $0.3.title,
                filePath: $0.4,
                perfBadge: $0.5,
                summary: $0.6,
                position: $0.7,
                defaultPosition: $0.7
            )
        }
    }

    static func makeEdges() -> [CallMapEdge] {
        [
            // Public API -> Fast Path & Update
            CallMapEdge(from: "attr_get", to: "tls_cache", label: "lookup"),
            CallMapEdge(from: "attr_get", to: "fast_clean", label: "clean outside rule"),
            CallMapEdge(from: "attr_get", to: "rule_read_raw", label: "inside rule"),
            CallMapEdge(from: "attr_get", to: "graph_update", label: "dirty / cold"),
            CallMapEdge(from: "attr_set", to: "tls_cache", label: "lookup"),
            CallMapEdge(from: "attr_set", to: "value_policy", label: "compare old/new"),
            CallMapEdge(from: "attr_set", to: "propagate_dirty", label: "if changed"),
            CallMapEdge(from: "attr_set", to: "ag_trace", label: "set_value"),
            CallMapEdge(from: "attr_init", to: "graph_storage", label: "allocate"),
            CallMapEdge(from: "attr_init", to: "subgraph_table", label: "register owner"),
            CallMapEdge(from: "attr_init", to: "ag_trace", label: "added_attribute"),
            CallMapEdge(from: "attr_keypath", to: "read_offset", label: "offset read"),
            CallMapEdge(from: "attr_keypath", to: "graph_update", label: "verify parent"),
            CallMapEdge(from: "indirect_attr", to: "node_table", label: "setSource"),
            CallMapEdge(from: "indirect_attr", to: "propagate_dirty", label: "rebind dirty"),
            CallMapEdge(from: "indirect_attr", to: "ag_trace", label: "set_source"),
            CallMapEdge(from: "subgraph_api", to: "subgraph_table", label: "create / invalidate"),
            CallMapEdge(from: "subgraph_api", to: "edge_table", label: "prune edges"),
            CallMapEdge(from: "subgraph_api", to: "page_table", label: "bump generation"),
            CallMapEdge(from: "subgraph_api", to: "ag_trace", label: "created / invalidate_sg"),
            CallMapEdge(from: "weak_attr", to: "page_table", label: "check generation"),

            // TLS Fast Path
            CallMapEdge(from: "tls_cache", to: "graph_storage", label: "TLS hit"),
            CallMapEdge(from: "tls_cache", to: "graph_registry", label: "TLS miss"),
            CallMapEdge(from: "graph_registry", to: "graph_storage", label: "resolve"),
            CallMapEdge(from: "fast_clean", to: "node_table", label: "read cached value"),
            CallMapEdge(from: "rule_read_raw", to: "register_dep", label: "record edge"),
            CallMapEdge(from: "rule_read_raw", to: "graph_update", label: "if dirty"),
            CallMapEdge(from: "rule_read_raw", to: "node_table", label: "read value"),

            // Update & Propagation Engine
            CallMapEdge(from: "graph_update", to: "step_frame", label: "push frame"),
            CallMapEdge(from: "graph_update", to: "resumable_rule", label: "if resumable"),
            CallMapEdge(from: "step_frame", to: "stack_budget", label: "check 64 KB"),
            CallMapEdge(from: "step_frame", to: "begin_run", label: "setup"),
            CallMapEdge(from: "step_frame", to: "finish_run", label: "commit"),
            CallMapEdge(from: "begin_run", to: "graph_storage", label: "scratch edges"),
            CallMapEdge(from: "begin_run", to: "ag_trace", label: "begin_update_attr"),
            CallMapEdge(from: "finish_run", to: "value_policy", label: "check equality"),
            CallMapEdge(from: "finish_run", to: "edge_table", label: "prune stale"),
            CallMapEdge(from: "finish_run", to: "ag_trace", label: "end_update_attr"),
            CallMapEdge(from: "propagate_dirty", to: "edge_table", label: "walk outputs"),
            CallMapEdge(from: "propagate_dirty", to: "node_table", label: "mark dirty"),
            CallMapEdge(from: "propagate_dirty", to: "ag_trace", label: "set_dirty"),
            CallMapEdge(from: "register_dep", to: "edge_table", label: "insert edge"),
            CallMapEdge(from: "register_dep", to: "ag_trace", label: "add_edge"),
            CallMapEdge(from: "resumable_rule", to: "node_table", label: "heap frames"),
            CallMapEdge(from: "resumable_rule", to: "value_policy", label: "commit output"),

            // Value Comparison
            CallMapEdge(from: "value_policy", to: "comp_cache", label: "get layout"),
            CallMapEdge(from: "comp_cache", to: "compare_values", label: "run plan"),
            CallMapEdge(from: "compare_values", to: "ag_trace", label: "compare_failed"),
            CallMapEdge(from: "read_offset", to: "node_table", label: "raw slice"),

            // Storage & Tracing
            CallMapEdge(from: "graph_storage", to: "node_table", label: "owns"),
            CallMapEdge(from: "graph_storage", to: "edge_table", label: "owns"),
            CallMapEdge(from: "graph_storage", to: "subgraph_table", label: "owns"),
            CallMapEdge(from: "graph_storage", to: "page_table", label: "owns"),
            CallMapEdge(from: "ag_trace", to: "trace_recorder", label: "record"),
            CallMapEdge(from: "graph_desc", to: "node_table", label: "dump DOT"),
            CallMapEdge(from: "graph_desc", to: "subgraph_table", label: "dump tree"),
        ]
    }

    static func makePresets() -> [CallPathPreset] {
        [
            CallPathPreset(
                id: "all",
                title: "All",
                focusNodeID: nil,
                highlightedNodes: [],
                caption: "Full SwiftAttributeGraph call map (31 real functions/modules, 56 call edges). Click any node to inspect callers, callees, and open its Popover."
            ),
            CallPathPreset(
                id: "warm_read",
                title: "Warm Read (~13 ns)",
                focusNodeID: "fast_clean",
                highlightedNodes: ["attr_get", "tls_cache", "fast_clean", "graph_storage", "node_table"],
                caption: "Warm Read Hot Path (~13.6 ns in Release): Attribute.value -> ThreadGraphCache (lock-free TLS) -> fastCleanBoxOutsideRule -> NodeTable (0 ARC, 0 update frames)."
            ),
            CallPathPreset(
                id: "write_pull",
                title: "Write + Pull",
                focusNodeID: "step_frame",
                highlightedNodes: ["attr_set", "value_policy", "comp_cache", "compare_values", "propagate_dirty", "edge_table", "node_table", "attr_get", "graph_update", "step_frame", "begin_run", "finish_run", "ag_trace"],
                caption: "Mutation + Lazy Pull: set -> ValuePolicy -> iterative BFS propagateDirty -> read -> Graph.update -> stepUpdateFrame (448 B/frame) -> beginNodeRun / finishNodeRun."
            ),
            CallPathPreset(
                id: "cutoff",
                title: "Equality Cut-Off",
                focusNodeID: "value_policy",
                highlightedNodes: ["attr_set", "tls_cache", "value_policy", "comp_cache", "compare_values", "finish_run"],
                caption: "Equality Cut-Off: ValuePolicy + ComparisonLayoutCache confirm new == old -> stops right here with ZERO propagateDirty work!"
            ),
            CallPathPreset(
                id: "offset",
                title: "KeyPath Offset",
                focusNodeID: "attr_keypath",
                highlightedNodes: ["attr_keypath", "read_offset", "graph_update", "node_table"],
                caption: "Zero-Copy Field Projection: Attribute[keyPath:] verifies parent via Graph.update and reads the typed field slice with ARC-safe readOffsetField."
            ),
            CallPathPreset(
                id: "subgraph",
                title: "Subgraph Teardown",
                focusNodeID: "subgraph_api",
                highlightedNodes: ["subgraph_api", "subgraph_table", "edge_table", "page_table", "weak_attr", "ag_trace"],
                caption: "Subgraph Teardown: Subgraph.invalidate frees owned nodes iteratively, prunes edges in O(1), bumps PageTable generations, and nulls WeakAttribute."
            ),
            CallPathPreset(
                id: "resumable",
                title: "Resumable 100k",
                focusNodeID: "resumable_rule",
                highlightedNodes: ["attr_get", "graph_update", "resumable_rule", "node_table", "value_policy"],
                caption: "Deep Cold Chain (100,000+ levels): Graph.update dispatches ResumableRule onto an explicit heap state machine (~38.8 ms Release, zero call-stack growth)."
            ),
        ]
    }
}

// MARK: - Top-Trailing Floating Inspector Card (Replaces NSPopover)

@MainActor
final class FloatingNodeInspectorCard: NSVisualEffectView {
    private let iconView = NSImageView()
    private let badgeLabel = NSTextField(labelWithString: "")
    private let titleLabel = NSTextField(labelWithString: "")
    private let fileLabel = NSTextField(labelWithString: "")
    private let summaryLabel = NSTextField(wrappingLabelWithString: "")
    private let callersHeader = NSTextField(labelWithString: "")
    private let callersStack = NSStackView()
    private let calleesHeader = NSTextField(labelWithString: "")
    private let calleesStack = NSStackView()
    private let closeBtn = NSButton(title: "✕", target: nil, action: nil)

    var onSelectNode: ((String) -> Void)?
    var onClose: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .hudWindow
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.borderWidth = 1.4
        layer?.borderColor = NSColor.separatorColor.themed
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.45
        layer?.shadowRadius = 14
        layer?.shadowOffset = CGSize(width: 0, height: -4)
        setupUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupUI() {
        let rootStack = NSStackView()
        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 6
        rootStack.translatesAutoresizingMaskIntoConstraints = false

        // Header row: icon + badge + close button
        let headerRow = NSStackView()
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 6

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.widthAnchor.constraint(equalToConstant: 16).isActive = true
        iconView.heightAnchor.constraint(equalToConstant: 16).isActive = true

        badgeLabel.font = .monospacedSystemFont(ofSize: 9.5, weight: .bold)

        let hSpacer = NSView()
        hSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        closeBtn.isBordered = false
        closeBtn.font = .systemFont(ofSize: 11, weight: .bold)
        closeBtn.contentTintColor = .secondaryLabelColor
        closeBtn.target = self
        closeBtn.action = #selector(closeTapped)

        headerRow.addArrangedSubview(iconView)
        headerRow.addArrangedSubview(badgeLabel)
        headerRow.addArrangedSubview(hSpacer)
        headerRow.addArrangedSubview(closeBtn)

        titleLabel.font = .monospacedSystemFont(ofSize: 13.5, weight: .bold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail

        fileLabel.font = .monospacedSystemFont(ofSize: 9.5, weight: .regular)
        fileLabel.textColor = .secondaryLabelColor
        fileLabel.lineBreakMode = .byTruncatingMiddle

        summaryLabel.font = .systemFont(ofSize: 11, weight: .regular)
        summaryLabel.textColor = .labelColor
        summaryLabel.preferredMaxLayoutWidth = 288

        let sep = NSBox()
        sep.boxType = .separator

        callersHeader.font = .systemFont(ofSize: 10, weight: .bold)
        callersHeader.textColor = .systemCyan
        callersStack.orientation = .vertical
        callersStack.alignment = .leading
        callersStack.spacing = 2

        calleesHeader.font = .systemFont(ofSize: 10, weight: .bold)
        calleesHeader.textColor = .systemGreen
        calleesStack.orientation = .vertical
        calleesStack.alignment = .leading
        calleesStack.spacing = 2

        rootStack.addArrangedSubview(headerRow)
        rootStack.addArrangedSubview(titleLabel)
        rootStack.addArrangedSubview(fileLabel)
        rootStack.addArrangedSubview(summaryLabel)
        rootStack.addArrangedSubview(sep)
        rootStack.addArrangedSubview(callersHeader)
        rootStack.addArrangedSubview(callersStack)
        rootStack.addArrangedSubview(calleesHeader)
        rootStack.addArrangedSubview(calleesStack)

        addSubview(rootStack)
        NSLayoutConstraint.activate([
            rootStack.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            rootStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            rootStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            rootStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            headerRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            titleLabel.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            fileLabel.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            sep.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            widthAnchor.constraint(equalToConstant: 318),
        ])
    }

    func update(node: CallMapNode, callers: [CallMapNode], callees: [CallMapNode]) {
        let color = node.color
        layer?.borderColor = color.withAlphaComponent(0.70).themed

        iconView.image = NSImage(systemSymbolName: node.sfSymbolName, accessibilityDescription: node.title)
            ?? NSImage(systemSymbolName: "questionmark.square.dashed", accessibilityDescription: node.title)
        iconView.contentTintColor = color

        badgeLabel.stringValue = "\(node.moduleName.uppercased())  •  \(node.perfBadge)"
        badgeLabel.textColor = color
        titleLabel.stringValue = node.title
        fileLabel.stringValue = node.filePath
        summaryLabel.stringValue = node.summary

        callersHeader.stringValue = "Called by (\(callers.count)) — Upstream:"
        populate(stack: callersStack, items: callers, tint: .systemCyan, emptyText: "Top-level entry point")

        calleesHeader.stringValue = "Calls (\(callees.count)) — Downstream:"
        populate(stack: calleesStack, items: callees, tint: .systemGreen, emptyText: "Leaf / storage endpoint")
    }

    private func populate(stack: NSStackView, items: [CallMapNode], tint: NSColor, emptyText: String) {
        for v in stack.arrangedSubviews {
            stack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        if items.isEmpty {
            let lbl = NSTextField(labelWithString: emptyText)
            lbl.font = .systemFont(ofSize: 10)
            lbl.textColor = .tertiaryLabelColor
            stack.addArrangedSubview(lbl)
            return
        }
        for item in items.prefix(5) {
            let btn = NSButton(title: "→ \(item.title)", target: self, action: #selector(chipTapped(_:)))
            btn.identifier = NSUserInterfaceItemIdentifier(item.id)
            btn.isBordered = false
            btn.font = .monospacedSystemFont(ofSize: 10.5, weight: .medium)
            btn.contentTintColor = tint
            stack.addArrangedSubview(btn)
        }
        if items.count > 5 {
            let more = NSTextField(labelWithString: "… +\(items.count - 5) more")
            more.font = .systemFont(ofSize: 9.5)
            more.textColor = .secondaryLabelColor
            stack.addArrangedSubview(more)
        }
    }

    @objc private func chipTapped(_ sender: NSButton) {
        if let id = sender.identifier?.rawValue {
            onSelectNode?(id)
        }
    }

    @objc private func closeTapped() {
        onClose?()
    }
}

// MARK: - Interactive Pannable / Zoomable / Draggable DAG Canvas

@MainActor
final class CallMapCanvasView: NSView {
    private(set) var mode: CallMapMode = .coreFlow
    private(set) var nodeStyle: CallMapNodeStyle = .symbols { didSet { contentVersion &+= 1 } }
    private(set) var memoryFocusMode: Bool = false { didSet { contentVersion &+= 1 } }
    private(set) var nodes: [CallMapNode] {
        didSet {
            // Dragging moves positions only; the index is rebuilt when the set of nodes changes.
            if oldValue.count != nodes.count || !oldValue.elementsEqual(nodes, by: { $0.id == $1.id }) { nodeIndex = nil }
            contentVersion &+= 1
        }
    }
    private var nodeIndex: [String: Int]?
    private(set) var edges: [CallMapEdge] {
        didSet {
            contentVersion &+= 1
            edgeLists = nil
        }
    }
    /// The edges into and out of each node, for the walks of ``selectNode(_:openPopover:)``: built once per set of edges.
    private var edgeLists: (incoming: [String: [CallMapEdge]], outgoing: [String: [CallMapEdge]])?
    private(set) var orderedModules: [String]
    private(set) var visibleModules: Set<String> { didSet { contentVersion &+= 1 } }
    private(set) var visibleNodeIDs: Set<String>? { didSet { contentVersion &+= 1 } }
    /// Changes whenever the nodes drawn, their positions or sizes, or the edges may have changed; the camera, the
    /// pointer and the highlights do not change it. Per-frame indexes and the minimap's image are kept until it does.
    private(set) var contentVersion = 0

    private(set) var zoom: CGFloat = 0.72
    private(set) var panOffset: NSPoint = NSPoint(x: 24, y: 20)

    private(set) var selectedNodeID: String? {
        // The memory focus draws the selection's neighborhood only.
        didSet { if memoryFocusMode && selectedNodeID != oldValue { contentVersion &+= 1 } }
    }
    private(set) var presetHighlightedNodes: Set<String> = []
    private(set) var searchMatches: Set<String> = []
    private var hoveredNodeID: String?

    /// Cached upstream callers & downstream callees for selectedNodeID
    private(set) var upstreamNodes: Set<String> = []
    private(set) var downstreamNodes: Set<String> = []
    private(set) var upstreamEdges: Set<CallMapEdge> = []
    private(set) var downstreamEdges: Set<CallMapEdge> = []

    /// Optional embedded popover card drawn inside canvas during off-screen tour rendering
    var inlinePreviewPopoverNodeID: String?

    var statusCaption: String = "1-click selects & updates top-right Inspector  •  Drag canvas/nodes  •  Pinch / ⌘+Scroll zoom"
    var onNodeSelected: ((CallMapNode?) -> Void)?
    var onNodePositionChanged: ((String, NSPoint) -> Void)?
    var onNodeDoubleClicked: ((CallMapNode, NSRect) -> Void)?
    /// ⌘-click on a node.
    var onNodeCommandClicked: ((String) -> Void)?
    var onBackgroundClicked: (() -> Void)?
    var onTransformChanged: ((CGFloat) -> Void)?
    var onCanvasRedraw: (() -> Void)?
    var panOnly = false
    var graphStudioStyle = false {
        didSet {
            contentVersion &+= 1
            needsDisplay = true
        }
    }
    private var preservesNodePositions = false

    // Cards view: rows with anchors, wired by dragging from a right anchor to a left one.
    /// The rows of every card; set from the studio's attribute graph.
    private(set) var cardPorts = CardPortLayout()
    /// A wire was dropped on a left anchor: the studio adds the link to the map.
    var onConnectPorts: ((CardAnchor, CardAnchor) -> Void)?
    /// The `+` of a card drawn by hand was clicked.
    var onAddPort: ((String) -> Void)?
    /// The wire being dragged, in view coordinates; `end` sticks to `snapped` when one is near.
    private(set) var wire: (source: CardAnchor, start: NSPoint, end: NSPoint, snapped: CardAnchor?)?
    private var hoveredAnchor: CardAnchor?

    /// Cards with rows and anchors: the Cards tab of the studio. The catalog explorer keeps its plain cards.
    var usesPortCards: Bool { graphStudioStyle && nodeStyle == .cards }

    // Pointer interaction state
    private enum DragMode {
        case none
        case panning(startMouse: NSPoint, startPan: NSPoint)
        case draggingNode(id: String, startMouse: NSPoint, startNodePos: NSPoint, didMove: Bool)
        case wiring
    }
    private var dragMode: DragMode = .none

    var nodeWorldSize: NSSize {
        guard graphStudioStyle else { return NSSize(width: 222, height: 76) }
        switch nodeStyle {
        case .symbols: return NSSize(width: 132, height: 132)
        case .compact: return NSSize(width: 220, height: 60)
        case .cards: return NSSize(width: 222, height: 76)
        }
    }
    private var nodeSize: NSSize { nodeWorldSize }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override convenience init(frame frameRect: NSRect) {
        self.init(frame: frameRect, startsEmpty: false)
    }

    init(frame frameRect: NSRect, startsEmpty: Bool) {
        nodes = startsEmpty ? [] : SwiftAttributeGraphCatalog.makeNodes()
        edges = startsEmpty ? [] : SwiftAttributeGraphCatalog.makeEdges()
        orderedModules = startsEmpty ? [] : CallMapLayer.allCases.map(\.title)
        visibleModules = Set(orderedModules)
        super.init(frame: frameRect)
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Coordinate Conversion

    func worldToView(_ pt: NSPoint) -> NSPoint {
        NSPoint(x: pt.x * zoom + panOffset.x, y: pt.y * zoom + panOffset.y)
    }

    func viewToWorld(_ pt: NSPoint) -> NSPoint {
        NSPoint(x: (pt.x - panOffset.x) / zoom, y: (pt.y - panOffset.y) / zoom)
    }

    func center(onWorld point: NSPoint) {
        panOffset = NSPoint(x: bounds.midX - point.x * zoom, y: bounds.midY - point.y * zoom)
        onTransformChanged?(zoom)
        needsDisplay = true
    }

    func viewRect(for node: CallMapNode) -> NSRect {
        let origin = worldToView(node.position)
        let size = worldSize(of: node.id)
        return NSRect(x: origin.x, y: origin.y, width: size.width * zoom, height: size.height * zoom)
    }

    /// A node's size in world units: in the Cards view, as tall as its rows.
    func worldSize(of id: String) -> NSSize {
        usesPortCards ? CardGeometry.size(of: id, in: cardPorts) : nodeSize
    }

    func setCardPorts(_ layout: CardPortLayout) {
        guard layout != cardPorts else { return }
        cardPorts = layout
        contentVersion &+= 1
        needsDisplay = true
    }

    // MARK: - Card anchors and wiring

    /// Where an anchor is drawn, in view coordinates. A row that is not drawn falls back to the header.
    func anchorViewPoint(_ anchor: CardAnchor) -> NSPoint? {
        guard let node = node(for: anchor.nodeID) else { return nil }
        let row = cardPorts.rowIndex(of: anchor.port, in: anchor.nodeID)
        let world = CardGeometry.anchorPoint(origin: node.position, row: row, side: anchor.side)
        return worldToView(world)
    }

    /// The anchors of the visible cards within `radius` view points of `point`, with where they are drawn.
    private func visibleAnchors(near point: NSPoint, radius: CGFloat, side: CardAnchorSide? = nil) -> [(key: CardAnchor, point: NSPoint)] {
        var anchors: [(key: CardAnchor, point: NSPoint)] = []
        for node in nodes where viewRect(for: node).insetBy(dx: -radius, dy: -radius).contains(point) && isDrawn(node) {
            let ports: [String?] = [nil] + cardPorts.shownPorts(of: node.id).ports.map(\.id)
            for (offset, port) in ports.enumerated() {
                for anchorSide in [CardAnchorSide.input, .output] where side == nil || side == anchorSide {
                    let world = CardGeometry.anchorPoint(origin: node.position, row: offset == 0 ? nil : offset - 1, side: anchorSide)
                    anchors.append((CardAnchor(nodeID: node.id, port: port, side: anchorSide), worldToView(world)))
                }
            }
        }
        return anchors
    }

    /// The anchor under a view point, within a few points of its circle.
    func hitTestAnchor(at viewPoint: NSPoint) -> CardAnchor? {
        guard usesPortCards else { return nil }
        let radius = max(7, 9 * zoom)
        return CardGeometry.snap(viewPoint, to: visibleAnchors(near: viewPoint, radius: radius), radius: radius)?.key
    }

    /// Starts a wire from the right anchor under `viewPoint`; `false` when there is none.
    @discardableResult
    func beginWire(at viewPoint: NSPoint) -> Bool {
        guard usesPortCards, !panOnly, let anchor = hitTestAnchor(at: viewPoint), anchor.side == .output,
              let start = anchorViewPoint(anchor) else { return false }
        wire = (anchor, start, viewPoint, nil)
        dragMode = .wiring
        needsDisplay = true
        return true
    }

    /// Follows the pointer; near a left anchor that may take the wire, the end sticks to it.
    func moveWire(to viewPoint: NSPoint) {
        guard let current = wire else { return }
        let targets = visibleAnchors(near: viewPoint, radius: CardGeometry.snapRadius, side: .input).filter {
            CardPortLayout.canConnect(current.source, $0.key, existing: edges)
        }
        let snapped = CardGeometry.snap(viewPoint, to: targets, radius: CardGeometry.snapRadius)
        wire = (current.source, current.start, snapped?.point ?? viewPoint, snapped?.key)
        needsDisplay = true
    }

    /// Drops the wire: on a left anchor it becomes a link, anywhere else it is discarded.
    func endWire() {
        guard let current = wire else { return }
        wire = nil
        if case .wiring = dragMode { dragMode = .none }
        needsDisplay = true
        if let target = current.snapped { onConnectPorts?(current.source, target) }
    }

    /// The card whose `+` button is under a view point.
    private func hitTestAddButton(at viewPoint: NSPoint) -> String? {
        guard usesPortCards else { return nil }
        let world = viewToWorld(viewPoint)
        return visibleNodes.last { node in
            cardPorts.addsPorts.contains(node.id)
                && CardGeometry.addButtonRect(origin: node.position, rows: CardGeometry.rowCount(cardPorts, node.id)).contains(world)
        }?.id
    }

    func node(for id: String) -> CallMapNode? {
        if nodeIndex == nil {
            nodeIndex = Dictionary(nodes.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
        return nodeIndex?[id].map { nodes[$0] }
    }

    /// Whether a node is drawn, without building the visible list.
    private func isDrawn(_ node: CallMapNode) -> Bool {
        if memoryFocusMode, let selected = selectedNodeID {
            return node.id == selected || edges.contains {
                ($0.from == selected && $0.to == node.id) || ($0.to == selected && $0.from == node.id)
            }
        }
        return visibleModules.contains(node.moduleName) && (visibleNodeIDs?.contains(node.id) ?? true)
    }

    func directCallers(of id: String) -> [CallMapNode] {
        let ids = Set(edges.filter { $0.to == id }.map(\.from))
        return nodes.filter { ids.contains($0.id) }
    }

    func directCallees(of id: String) -> [CallMapNode] {
        let ids = Set(edges.filter { $0.from == id }.map(\.to))
        return nodes.filter { ids.contains($0.id) }
    }

    // MARK: - Selection, Traversal & Camera

    func selectNode(_ id: String?, openPopover: Bool = false) {
        selectedNodeID = id
        upstreamNodes.removeAll()
        downstreamNodes.removeAll()
        upstreamEdges.removeAll()
        downstreamEdges.removeAll()

        if let id {
            if edgeLists == nil {
                var incoming: [String: [CallMapEdge]] = [:]
                var outgoing: [String: [CallMapEdge]] = [:]
                for edge in edges {
                    incoming[edge.to, default: []].append(edge)
                    outgoing[edge.from, default: []].append(edge)
                }
                edgeLists = (incoming, outgoing)
            }
            let incoming = edgeLists?.incoming ?? [:], outgoing = edgeLists?.outgoing ?? [:]
            var q: [String] = [id]
            var seen: Set<String> = [id]
            var cursor = 0
            while cursor < q.count {
                let cur = q[cursor]
                cursor += 1
                for e in incoming[cur, default: []] {
                    upstreamEdges.insert(e)
                    if seen.insert(e.from).inserted {
                        upstreamNodes.insert(e.from)
                        q.append(e.from)
                    }
                }
            }
            q = [id]
            seen = [id]
            cursor = 0
            while cursor < q.count {
                let cur = q[cursor]
                cursor += 1
                for e in outgoing[cur, default: []] {
                    downstreamEdges.insert(e)
                    if seen.insert(e.to).inserted {
                        downstreamNodes.insert(e.to)
                        q.append(e.to)
                    }
                }
            }
        }
        needsDisplay = true

        if openPopover, let id, let n = node(for: id) {
            onNodeDoubleClicked?(n, viewRect(for: n))
        }
        onNodeSelected?(id.flatMap { node(for: $0) })
    }

    func applyPreset(_ preset: CallPathPreset) {
        presetHighlightedNodes = preset.highlightedNodes
        statusCaption = preset.caption
        if let focus = preset.focusNodeID {
            selectNode(focus, openPopover: false)
        } else {
            selectNode(nil, openPopover: false)
        }
        needsDisplay = true
    }

    func applySearch(_ query: String) {
        setSearchMatches(CallMapSearch.matches(query, nodes: nodes))
    }

    func setSearchMatches(_ matches: Set<String>) {
        searchMatches = matches
        needsDisplay = true
    }

    /// Nodes currently drawn on the canvas (respects Xcode Memory Graph focus mode when enabled).
    var visibleNodes: [CallMapNode] {
        if memoryFocusMode, let selID = selectedNodeID {
            let directUp = Set(edges.filter { $0.to == selID }.map(\.from))
            let directDown = Set(edges.filter { $0.from == selID }.map(\.to))
            let allowed = directUp.union(directDown).union([selID])
            return nodes.filter { allowed.contains($0.id) }
        }
        return nodes.filter { visibleModules.contains($0.moduleName) && (visibleNodeIDs?.contains($0.id) ?? true) }
    }

    func setVisibleNodeIDs(_ ids: Set<String>?) {
        visibleNodeIDs = ids
        needsDisplay = true
    }

    func setNodeStyle(_ style: CallMapNodeStyle) {
        nodeStyle = style
        needsDisplay = true
    }

    func setMemoryFocusMode(_ enabled: Bool, refit: Bool = true) {
        memoryFocusMode = enabled
        if enabled {
            if selectedNodeID == nil {
                let defaultID = (mode == .fullFramework) ? "file_Update_Graph_Update" : "step_frame"
                selectNode(defaultID, openPopover: false)
            }
            layoutMemoryGraphFocus()
        } else if !preservesNodePositions {
            compactVisibleColumns()
        }
        if refit {
            fitAll()
        } else {
            needsDisplay = true
        }
    }

    /// Arranges Callers (left) -> Selected Node (center) -> Callees (right), identical to Xcode's Memory Graph Debugger.
    func layoutMemoryGraphFocus() {
        guard memoryFocusMode, let selID = selectedNodeID else { return }
        let directUp = nodes.filter { n in edges.contains { $0.from == n.id && $0.to == selID } }
        let directDown = nodes.filter { n in edges.contains { $0.from == selID && $0.to == n.id } }

        let rowStep: CGFloat = 114
        let centerX: CGFloat = 540
        let leftX: CGFloat = 120
        let rightX: CGFloat = 960
        let maxSide = max(1, max(directUp.count, directDown.count))
        let totalH = CGFloat(maxSide - 1) * rowStep
        let centerY: CGFloat = 110 + totalH * 0.5

        let upStartY = centerY - CGFloat(max(0, directUp.count - 1)) * rowStep * 0.5
        let downStartY = centerY - CGFloat(max(0, directDown.count - 1)) * rowStep * 0.5

        let upPos = Dictionary(uniqueKeysWithValues: directUp.enumerated().map {
            ($0.element.id, NSPoint(x: leftX, y: upStartY + CGFloat($0.offset) * rowStep))
        })
        let downPos = Dictionary(uniqueKeysWithValues: directDown.enumerated().map {
            ($0.element.id, NSPoint(x: rightX, y: downStartY + CGFloat($0.offset) * rowStep))
        })

        for i in nodes.indices {
            let id = nodes[i].id
            if id == selID {
                nodes[i].position = NSPoint(x: centerX, y: centerY)
            } else if let p = upPos[id] {
                nodes[i].position = p
            } else if let p = downPos[id] {
                nodes[i].position = p
            }
        }
        if let sel = node(for: selID) {
            statusCaption = "Memory Graph Focus: \(sel.title)  •  \(directUp.count) Callers (Left) → Selected → \(directDown.count) Callees (Right)  •  Double-click for Popover"
        }
    }

    func setMode(_ newMode: CallMapMode) {
        mode = newMode
        preservesNodePositions = false
        selectedNodeID = nil
        presetHighlightedNodes.removeAll()
        upstreamNodes.removeAll()
        downstreamNodes.removeAll()
        upstreamEdges.removeAll()
        downstreamEdges.removeAll()
        inlinePreviewPopoverNodeID = nil

        switch newMode {
        case .coreFlow:
            nodes = SwiftAttributeGraphCatalog.makeNodes()
            edges = SwiftAttributeGraphCatalog.makeEdges()
            orderedModules = CallMapLayer.allCases.map(\.title)
            visibleModules = Set(orderedModules)
            statusCaption = "Core Flow (31 functions) — 1-click selects & traces, double-click opens Popover."
        case .fullFramework:
            nodes = FullFrameworkCatalog.makeNodes()
            edges = FullFrameworkCatalog.makeEdges()
            orderedModules = FullFrameworkCatalog.modules
            visibleModules = Set(orderedModules)
            statusCaption = "Full Framework (126 real Swift files, 14 modules) — pick any file in the left Navigator or toggle Memory Focus!"
        }
        if memoryFocusMode {
            let defaultID = (newMode == .fullFramework) ? "file_Update_Graph_Update" : "step_frame"
            selectNode(defaultID, openPopover: false)
            layoutMemoryGraphFocus()
        } else {
            compactVisibleColumns()
        }
        fitAll()
    }

    func setProjectGraph(nodes: [CallMapNode], edges: [CallMapEdge], modules: [String],
                         preservePositions: Bool = false, refit: Bool = true) {
        mode = .fullFramework
        preservesNodePositions = preservePositions
        memoryFocusMode = false
        visibleNodeIDs = nil
        selectedNodeID = nil
        presetHighlightedNodes.removeAll()
        upstreamNodes.removeAll()
        downstreamNodes.removeAll()
        upstreamEdges.removeAll()
        downstreamEdges.removeAll()
        inlinePreviewPopoverNodeID = nil
        self.nodes = nodes
        self.edges = edges
        orderedModules = modules
        visibleModules = Set(modules)
        if !preservesNodePositions { compactVisibleColumns() }
        if refit { fitAll() } else { needsDisplay = true }
        onNodeSelected?(nil)
    }

    func setVisibleModules(_ newSet: Set<String>, refit: Bool = true) {
        visibleModules = newSet
        if !memoryFocusMode, let sel = selectedNodeID, let n = node(for: sel), !visibleModules.contains(n.moduleName) {
            selectNode(nil, openPopover: false)
        }
        if !memoryFocusMode && !preservesNodePositions {
            compactVisibleColumns()
        }
        if refit {
            fitAll()
        } else {
            needsDisplay = true
        }
    }

    func toggleModule(_ moduleName: String) {
        if memoryFocusMode {
            memoryFocusMode = false
        }
        if visibleModules.contains(moduleName) {
            visibleModules.remove(moduleName)
        } else {
            visibleModules.insert(moduleName)
        }
        setVisibleModules(visibleModules, refit: true)
    }

    /// Re-packs visible module columns horizontally with generous breathing room.
    private func compactVisibleColumns() {
        if graphStudioStyle {
            // The studio gathers each visible module into a compact block, as the Groups view does.
            let visible = nodes.filter { visibleModules.contains($0.moduleName) }
            let layout = ModuleBlockLayout.layout(visible.map { .init(id: $0.id, module: $0.moduleName) },
                                                  links: edges.map { ($0.from, $0.to) }, cell: ProjectGraphDisplay.layoutCell)
            for i in nodes.indices {
                if let point = layout.positions[nodes[i].id] { nodes[i].position = point }
            }
            return
        }
        let activeOrder = orderedModules.filter { visibleModules.contains($0) }
        let colIndex = Dictionary(uniqueKeysWithValues: activeOrder.enumerated().map { ($0.element, $0.offset) })
        let colStep: CGFloat = 338
        let rowStep: CGFloat = graphStudioStyle && nodeStyle == .symbols ? 158 : ((mode == .fullFramework) ? 118 : 142)
        var rowCounters: [String: Int] = [:]

        for i in nodes.indices {
            let mod = nodes[i].moduleName
            guard let col = colIndex[mod] else { continue }
            if mode == .coreFlow && visibleModules.count == orderedModules.count {
                nodes[i].position = nodes[i].defaultPosition
            } else {
                let row = rowCounters[mod, default: 0]
                rowCounters[mod] = row + 1
                nodes[i].position = NSPoint(x: 70 + CGFloat(col) * colStep, y: 100 + CGFloat(row) * rowStep)
            }
        }
    }

    func focusOnNode(_ id: String, targetZoom: CGFloat? = nil, openPopover: Bool = false) {
        guard var n = node(for: id) else { return }
        if memoryFocusMode {
            selectNode(id, openPopover: false)
            layoutMemoryGraphFocus()
            fitAll()
            if openPopover, let refreshed = node(for: id) {
                onNodeDoubleClicked?(refreshed, viewRect(for: refreshed))
            }
            return
        }
        if !visibleModules.contains(n.moduleName) {
            visibleModules.insert(n.moduleName)
            if !preservesNodePositions { compactVisibleColumns() }
            if let refreshed = node(for: id) { n = refreshed }
        }
        if let tz = targetZoom {
            zoom = max(0.22, min(2.0, tz))
        }
        let cx = n.position.x + worldSize(of: n.id).width * 0.5
        let cy = n.position.y + worldSize(of: n.id).height * 0.5
        panOffset = NSPoint(
            x: bounds.width * 0.46 - cx * zoom,
            y: bounds.height * 0.48 - cy * zoom
        )
        onTransformChanged?(zoom)
        selectNode(id, openPopover: openPopover)
    }

    /// The studio zooms out far enough to show a whole project's module blocks, as the Groups view does.
    var minimumZoom: CGFloat { graphStudioStyle ? 0.02 : 0.22 }

    func fitAll() {
        let active = visibleNodes
        guard !active.isEmpty, bounds.width > 50, bounds.height > 50 else {
            needsDisplay = true
            return
        }
        var minX = CGFloat.greatestFiniteMagnitude
        var minY = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude
        var maxY = -CGFloat.greatestFiniteMagnitude
        for n in active {
            minX = min(minX, n.position.x)
            minY = min(minY, n.position.y - 38)
            maxX = max(maxX, n.position.x + worldSize(of: n.id).width)
            maxY = max(maxY, n.position.y + worldSize(of: n.id).height)
        }
        let worldW = max(200, maxX - minX)
        let worldH = max(200, maxY - minY)
        let availW = max(100, bounds.width - 48)
        let availH = max(100, bounds.height - 96)
        let scale = max(minimumZoom, min(1.25, min(availW / worldW, availH / worldH)))
        zoom = scale
        panOffset = NSPoint(
            x: (bounds.width - worldW * scale) * 0.5 - minX * scale,
            y: 20 + (availH - worldH * scale) * 0.5 - minY * scale
        )
        onTransformChanged?(zoom)
        needsDisplay = true
    }

    func resetLayout() {
        visibleModules = Set(orderedModules)
        for i in nodes.indices {
            nodes[i].position = nodes[i].defaultPosition
        }
        compactVisibleColumns()
        fitAll()
    }

    func pan(by delta: NSPoint) {
        panOffset = NSPoint(x: panOffset.x + delta.x, y: panOffset.y + delta.y)
        needsDisplay = true
    }

    func setZoom(_ newZoom: CGFloat, around viewPoint: NSPoint? = nil) {
        let clamped = max(minimumZoom, min(2.2, newZoom))
        let anchor = viewPoint ?? NSPoint(x: bounds.midX, y: bounds.midY)
        let worldAnchor = viewToWorld(anchor)
        zoom = clamped
        panOffset = NSPoint(
            x: anchor.x - worldAnchor.x * zoom,
            y: anchor.y - worldAnchor.y * zoom
        )
        onTransformChanged?(zoom)
        needsDisplay = true
    }

    // MARK: - Mouse / Trackpad Events

    private func hitTestNode(at viewPoint: NSPoint) -> Int? {
        let wp = viewToWorld(viewPoint)
        for i in nodes.indices.reversed() {
            let size = worldSize(of: nodes[i].id)
            // Cheap bounds test first; the visibility check only for nodes under the pointer.
            guard wp.x >= nodes[i].position.x, wp.y >= nodes[i].position.y,
                  wp.x <= nodes[i].position.x + size.width, wp.y <= nodes[i].position.y + size.height,
                  isDrawn(nodes[i]) else { continue }
            let r = NSRect(origin: nodes[i].position, size: worldSize(of: nodes[i].id))
            if r.contains(wp) {
                return i
            }
        }
        return nil
    }

    override func mouseMoved(with event: NSEvent) {
        pointerMoved(to: convert(event.locationInWindow, from: nil))
    }

    /// Hover tracking for a pointer at a view point.
    func pointerMoved(to pt: NSPoint) {
        let hitID = hitTestNode(at: pt).map { nodes[$0].id }
        let anchor = hitTestAnchor(at: pt)
        if hitID != hoveredNodeID || anchor != hoveredAnchor {
            hoveredNodeID = hitID
            hoveredAnchor = anchor
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if event.modifierFlags.contains(.command), let idx = hitTestNode(at: pt) {
            onNodeCommandClicked?(nodes[idx].id)
            return
        }
        if !panOnly, let id = hitTestAddButton(at: pt) {
            onAddPort?(id)
            return
        }
        if beginWire(at: pt) { return }
        if !panOnly, let idx = hitTestNode(at: pt) {
            let n = nodes[idx]
            dragMode = .draggingNode(id: n.id, startMouse: pt, startNodePos: n.position, didMove: false)
        } else {
            dragMode = .panning(startMouse: pt, startPan: panOffset)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        switch dragMode {
        case .none:
            break
        case .wiring:
            moveWire(to: pt)
        case .panning(let startMouse, let startPan):
            panOffset = NSPoint(x: startPan.x + (pt.x - startMouse.x), y: startPan.y + (pt.y - startMouse.y))
            needsDisplay = true
        case .draggingNode(let id, let startMouse, let startNodePos, _):
            let dx = (pt.x - startMouse.x) / zoom
            let dy = (pt.y - startMouse.y) / zoom
            if hypot(pt.x - startMouse.x, pt.y - startMouse.y) > 3 {
                dragMode = .draggingNode(id: id, startMouse: startMouse, startNodePos: startNodePos, didMove: true)
                if let idx = nodes.firstIndex(where: { $0.id == id }) {
                    nodes[idx].position = NSPoint(x: startNodePos.x + dx, y: startNodePos.y + dy)
                    needsDisplay = true
                }
            }
        }
    }

    override func mouseUp(with event: NSEvent) {
        let mode = dragMode
        dragMode = .none
        switch mode {
        case .wiring:
            endWire()
        case .draggingNode(let id, _, _, let didMove):
            if didMove, let node = node(for: id) {
                onNodePositionChanged?(id, node.position)
            } else if !didMove {
                // Single click selects, highlights routes, and shows the top-trailing Floating Inspector Card!
                if memoryFocusMode {
                    selectNode(id, openPopover: true)
                    layoutMemoryGraphFocus()
                    fitAll()
                } else {
                    selectNode(id, openPopover: true)
                }
            }
        case .panning(let startMouse, _):
            let pt = convert(event.locationInWindow, from: nil)
            if !panOnly && hypot(pt.x - startMouse.x, pt.y - startMouse.y) <= 3 {
                if !memoryFocusMode {
                    presetHighlightedNodes.removeAll()
                    selectNode(nil, openPopover: false)
                }
                onBackgroundClicked?()
            }
        case .none:
            break
        }
    }

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.option) {
            let pt = convert(event.locationInWindow, from: nil)
            let factor: CGFloat = 1.0 + event.scrollingDeltaY * 0.012
            setZoom(zoom * factor, around: pt)
        } else {
            panOffset.x += event.scrollingDeltaX * 1.4
            panOffset.y += event.scrollingDeltaY * 1.4
            needsDisplay = true
        }
    }

    override func magnify(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        setZoom(zoom * (1.0 + event.magnification), around: pt)
    }

    // MARK: - CoreGraphics Drawing

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        // Canvas background + rounded border
        let outer = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1),
                                 xRadius: graphStudioStyle ? 0 : 10, yRadius: graphStudioStyle ? 0 : 10)
        (graphStudioStyle ? StudioTheme.canvas : .controlBackgroundColor).setFill()
        outer.fill()

        NSGraphicsContext.saveGraphicsState()
        outer.addClip()

        // Blueprint dot grid in world space
        drawDotGrid()
        if graphStudioStyle && !memoryFocusMode { drawModuleRegions(drawIndex()) }

        // Layer column headers in world space
        if !graphStudioStyle || memoryFocusMode { drawLayerHeaders() }

        let hasSelection = (selectedNodeID != nil)
        let hasPreset = !presetHighlightedNodes.isEmpty
        let hasSearch = !searchMatches.isEmpty

        let index = drawIndex()
        var colors = AlphaColorCache()

        // 1. Draw non-highlighted edges first (and sibling-to-sibling edges in Memory Focus mode very subtly). Only
        // edges whose curve reaches the view are looked at further; the highlighted ones wait for step 2.
        var highlightedEdges: [(index: Int, curve: EdgeCurve)] = []
        for edgeIndex in edges.indices {
            let from = Int(index.edgeEnds[edgeIndex * 2]), to = Int(index.edgeEnds[edgeIndex * 2 + 1])
            guard from >= 0, to >= 0, let curve = edgeCurve(edgeIndex, from: from, to: to, index: index) else { continue }
            let edge = edges[edgeIndex]
            let isUp = memoryFocusMode ? (edge.to == selectedNodeID) : upstreamEdges.contains(edge)
            let isDown = memoryFocusMode ? (edge.from == selectedNodeID) : downstreamEdges.contains(edge)
            let isPresetEdge = hasPreset && presetHighlightedNodes.contains(edge.from) && presetHighlightedNodes.contains(edge.to)
            if isUp || isDown || isPresetEdge {
                highlightedEdges.append((edgeIndex, curve))
                continue
            }
            let isDirectToSelected = (selectedNodeID != nil) && (edge.from == selectedNodeID || edge.to == selectedNodeID)
            let baseAlpha: CGFloat = memoryFocusMode ? 0.12 : ((mode == .fullFramework) ? 0.11 : 0.22)
            let alpha: CGFloat = graphStudioStyle ? 0.68 : ((hasSelection || hasPreset) ? (isDirectToSelected ? 0.25 : 0.08) : baseAlpha)
            let base = graphStudioStyle ? nodes[to].color : .secondaryLabelColor
            let color = colors.color(base, alpha: alpha)
            if usesPortCards {
                drawPortEdge(curve, color: color, lineWidth: max(0.75, 1.35 * zoom),
                             label: zoom >= 0.56 && !edge.label.isEmpty ? edge.label : nil)
                continue
            }
            drawCallEdge(curve, color: color,
                         lineWidth: max(0.75, (graphStudioStyle ? 1.35 : 0.9) * zoom),
                         label: graphStudioStyle && zoom >= 0.56 && !edge.label.isEmpty ? edge.label : nil,
                         pillAccent: graphStudioStyle ? colors.color(base, alpha: nil) : nil)
        }

        // 2. Draw highlighted edges on top — thin, translucent, refined stroke + open chevron arrowhead
        for (edgeIndex, curve) in highlightedEdges {
            let edge = edges[edgeIndex]
            let isUp = memoryFocusMode ? (edge.to == selectedNodeID) : upstreamEdges.contains(edge)
            let isDown = memoryFocusMode ? (edge.from == selectedNodeID) : downstreamEdges.contains(edge)
            let isPresetEdge = hasPreset && presetHighlightedNodes.contains(edge.from) && presetHighlightedNodes.contains(edge.to)

            let baseColor: NSColor
            if graphStudioStyle {
                baseColor = nodes[Int(index.edgeEnds[edgeIndex * 2 + 1])].color
            } else if isUp {
                baseColor = .systemCyan
            } else if isDown {
                baseColor = .systemGreen
            } else {
                baseColor = .systemOrange
            }
            let isDirect = (edge.from == selectedNodeID || edge.to == selectedNodeID)
            let edgeAlpha: CGFloat = isDirect || isPresetEdge ? 0.68 : 0.34
            let width: CGFloat = isDirect || isPresetEdge ? max(1.0, 1.35 * zoom) : max(0.85, 1.05 * zoom)
            let showLabel = zoom >= 0.56 && (!graphStudioStyle || !edge.label.isEmpty) && (isDirect || isPresetEdge)
            if usesPortCards {
                drawPortEdge(curve, color: colors.color(baseColor, alpha: edgeAlpha), lineWidth: width, label: showLabel ? edge.label : nil)
                continue
            }
            drawCallEdge(curve, color: colors.color(baseColor, alpha: edgeAlpha), lineWidth: width, label: showLabel ? edge.label : nil,
                         pillAccent: colors.color(baseColor, alpha: nil))
        }

        // 3. Draw visible nodes; in the studio, nodes off screen are skipped before anything else is looked up.
        for nodeIndex in index.drawn {
            if graphStudioStyle {
                let rect = viewRect(at: nodeIndex, in: index)
                guard rect.insetBy(dx: -30 * zoom - 10, dy: -30 * zoom - 10).intersects(bounds) else { continue }
            }
            let n = nodes[nodeIndex]
            let isSelected = (n.id == selectedNodeID)
            let isUp = upstreamNodes.contains(n.id)
            let isDown = downstreamNodes.contains(n.id)
            let isPreset = presetHighlightedNodes.contains(n.id)
            let isSearchMatch = searchMatches.contains(n.id)
            let isHovered = (n.id == hoveredNodeID)

            let dimmed: Bool
            if hasSearch {
                dimmed = !isSearchMatch && !isSelected
            } else if hasSelection {
                dimmed = !(isSelected || isUp || isDown || isPreset)
            } else if hasPreset {
                dimmed = !isPreset
            } else {
                dimmed = false
            }

            drawCallNode(
                n,
                isSelected: isSelected,
                isUpstream: isUp,
                isDownstream: isDown,
                isPreset: isPreset,
                isSearchMatch: isSearchMatch,
                isHovered: isHovered,
                dimmed: dimmed
            )
        }

        // The wire being dragged, over the cards.
        if let wire {
            drawWire(from: wire.start, to: wire.end, color: (node(for: wire.source.nodeID)?.color ?? .controlAccentColor),
                     lineWidth: max(1.2, 1.8 * zoom), dashed: wire.snapped == nil)
        }

        // 4. Optional embedded popover preview card (used only during off-screen tour rendering)
        if let popID = inlinePreviewPopoverNodeID, let popIndex = index.drawnByID[popID] {
            drawInlinePopoverPreview(for: nodes[popIndex])
        }

        trimNodeSprites()

        // 5. Bottom floating HUD bar (caption + legend)
        drawBottomHUD()

        NSGraphicsContext.restoreGraphicsState()

        if !graphStudioStyle {
            NSColor.separatorColor.setStroke()
            outer.lineWidth = 1
            outer.stroke()
        }
        onCanvasRedraw?()
    }

    private func drawDotGrid() {
        let spacing = max(14, 28 * zoom)
        let ox = panOffset.x.truncatingRemainder(dividingBy: spacing)
        let oy = panOffset.y.truncatingRemainder(dividingBy: spacing)
        (graphStudioStyle ? StudioTheme.ink.withAlphaComponent(0.12) : NSColor.tertiaryLabelColor.withAlphaComponent(0.16)).setFill()
        var dots: [NSRect] = []
        var x = ox
        while x < bounds.width {
            var y = oy
            while y < bounds.height - 46 {
                dots.append(NSRect(x: x, y: y, width: 1.5, height: 1.5))
                y += spacing
            }
            x += spacing
        }
        NSGraphicsContext.current?.cgContext.fill(dots)
    }

    private func drawLayerHeaders() {
        if memoryFocusMode, let selID = selectedNodeID, let sel = node(for: selID) {
            // Xcode Memory Graph column headers: CALLERS (LEFT) | SELECTED (CENTER) | CALLEES (RIGHT)
            let directUp = visibleNodes.filter { n in n.id != selID && edges.contains { e in e.from == n.id && e.to == selID } }
            let directDown = visibleNodes.filter { n in n.id != selID && edges.contains { e in e.from == selID && e.to == n.id } }
            let minY = visibleNodes.map(\.position.y).min() ?? sel.position.y
            let headerSpecs: [(CGFloat, String, NSColor)] = [
                (120, "CALLERS (\(directUp.count))", .systemCyan),
                (540, "SELECTED NODE", sel.color),
                (960, "CALLEES (\(directDown.count))", .systemGreen),
            ]
            for (wx, title, color) in headerSpecs {
                drawHeaderPill(worldPos: NSPoint(x: wx, y: minY - 46), title: title, color: color)
            }
            return
        }

        // Group visible nodes by module to position each header right above its live column
        var colInfo: [String: (minX: CGFloat, minY: CGFloat, color: NSColor, count: Int)] = [:]
        for n in visibleNodes {
            if let existing = colInfo[n.moduleName] {
                colInfo[n.moduleName] = (min(existing.minX, n.position.x), min(existing.minY, n.position.y), existing.color, existing.count + 1)
            } else {
                colInfo[n.moduleName] = (n.position.x, n.position.y, n.layer.color, 1)
            }
        }
        for mod in orderedModules where visibleModules.contains(mod) {
            guard let info = colInfo[mod] else { continue }
            let labelText = (mode == .fullFramework) ? "\(mod.uppercased()) (\(info.count))" : mod.uppercased()
            drawHeaderPill(worldPos: NSPoint(x: info.minX, y: info.minY - 42), title: labelText, color: info.color)
        }
    }

    private func drawHeaderPill(worldPos: NSPoint, title: String, color: NSColor) {
        let p = worldToView(worldPos)
        let pillW = nodeSize.width * zoom
        let pillH = max(14, 24 * zoom)
        let rect = NSRect(x: p.x, y: p.y, width: pillW, height: pillH)
        let path = NSBezierPath(roundedRect: rect, xRadius: 6 * zoom, yRadius: 6 * zoom)
        color.withAlphaComponent(0.18).setFill()
        path.fill()
        color.withAlphaComponent(0.55).setStroke()
        path.lineWidth = 1
        path.stroke()

        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingTail
        let fontSize = max(6.5, 10.2 * zoom)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .bold),
            .foregroundColor: color,
            .paragraphStyle: style,
        ]
        NSAttributedString(string: title, attributes: attrs)
            .draw(in: NSRect(x: rect.minX + 4, y: rect.minY + (pillH - fontSize * 1.25) * 0.5, width: rect.width - 8, height: fontSize * 1.4))
    }

    /// An edge's cubic Bézier in view coordinates.
    private struct EdgeCurve {
        let p1: NSPoint
        let c1: NSPoint
        let c2: NSPoint
        let p2: NSPoint
    }

    /// Everything a frame needs that changes only with ``contentVersion``: the nodes drawn (as ``visibleNodes``),
    /// every node's position and size, and the drawn node at each end of every edge.
    private struct DrawIndex {
        var version = -1
        var drawn: [Int] = []
        var drawnByID: [String: Int] = [:]
        var positions: [NSPoint] = []
        var sizes: [NSSize] = []
        /// Node indices of each edge's ends (from, to), `-1` when that end is not drawn.
        var edgeEnds: [Int32] = []
        /// In the Cards view, the world points of each edge's anchors (start, end).
        var anchors: [NSPoint] = []
        /// In the studio, the world area around each visible module's nodes, in module order.
        var regions: [(module: String, rect: NSRect)] = []
    }

    /// The room left around a module's nodes in its outline, in world points.
    static let moduleRegionPadding: CGFloat = 36

    /// The world area outlined around each visible module, as the Groups view gathers them.
    var moduleRegions: [String: NSRect] {
        Dictionary(drawIndex().regions.map { ($0.module, $0.rect) }, uniquingKeysWith: { first, _ in first })
    }

    /// The color of a module's outline; the studio passes the Groups palette. Without it, the first node's color.
    var moduleColor: ((String) -> NSColor)? {
        didSet { needsDisplay = true }
    }

    private var cachedDrawIndex = DrawIndex()

    private func drawIndex() -> DrawIndex {
        if cachedDrawIndex.version == contentVersion { return cachedDrawIndex }
        var index = DrawIndex()
        index.version = contentVersion
        index.positions = nodes.map(\.position)
        index.sizes = nodes.map { worldSize(of: $0.id) }
        // The same nodes as `visibleNodes`, by index.
        var focusIDs: Set<String>?
        if memoryFocusMode, let selID = selectedNodeID {
            focusIDs = Set(edges.filter { $0.to == selID }.map(\.from)).union(edges.filter { $0.from == selID }.map(\.to)).union([selID])
        }
        for (offset, node) in nodes.enumerated() {
            let drawn = focusIDs.map { $0.contains(node.id) }
                ?? (visibleModules.contains(node.moduleName) && (visibleNodeIDs?.contains(node.id) ?? true))
            guard drawn else { continue }
            index.drawn.append(offset)
            if index.drawnByID[node.id] == nil { index.drawnByID[node.id] = offset }
        }
        index.edgeEnds.reserveCapacity(edges.count * 2)
        for edge in edges {
            index.edgeEnds.append(Int32(index.drawnByID[edge.from] ?? -1))
            index.edgeEnds.append(Int32(index.drawnByID[edge.to] ?? -1))
        }
        if usesPortCards {
            index.anchors.reserveCapacity(edges.count * 2)
            for (edgeIndex, edge) in edges.enumerated() {
                let from = Int(index.edgeEnds[edgeIndex * 2]), to = Int(index.edgeEnds[edgeIndex * 2 + 1])
                guard from >= 0, to >= 0 else {
                    index.anchors += [.zero, .zero]
                    continue
                }
                index.anchors.append(CardGeometry.anchorPoint(origin: index.positions[from],
                                                              row: cardPorts.rowIndex(of: edge.sourcePort, in: edge.from), side: .output))
                index.anchors.append(CardGeometry.anchorPoint(origin: index.positions[to],
                                                              row: cardPorts.rowIndex(of: edge.targetPort, in: edge.to), side: .input))
            }
        }
        if graphStudioStyle && !memoryFocusMode {
            var bounds: [String: NSRect] = [:]
            for offset in index.drawn {
                let rect = NSRect(origin: index.positions[offset], size: index.sizes[offset])
                let module = nodes[offset].moduleName
                bounds[module] = bounds[module].map { $0.union(rect) } ?? rect
            }
            let padding = Self.moduleRegionPadding
            index.regions = orderedModules.compactMap { module in
                bounds[module].map { (module, $0.insetBy(dx: -padding, dy: -padding)) }
            }
        }
        cachedDrawIndex = index
        return index
    }

    /// Outlines each module behind its nodes, with its name above, like the Groups view.
    private func drawModuleRegions(_ index: DrawIndex) {
        guard !index.regions.isEmpty else { return }
        var firstColor: [String: NSColor] = [:]
        if moduleColor == nil {
            for offset in index.drawn where firstColor[nodes[offset].moduleName] == nil {
                firstColor[nodes[offset].moduleName] = nodes[offset].color
            }
        }
        let fontSize = min(22, max(10, 15 * zoom))
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        for region in index.regions {
            let origin = worldToView(region.rect.origin)
            let rect = NSRect(x: origin.x, y: origin.y, width: region.rect.width * zoom, height: region.rect.height * zoom)
            guard rect.insetBy(dx: -40, dy: -40).intersects(bounds) else { continue }
            let color = moduleColor?(region.module) ?? firstColor[region.module] ?? StudioTheme.neutralNode
            let radius = min(28, max(8, 24 * zoom))
            let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
            color.withAlphaComponent(0.07).setFill()
            path.fill()
            color.withAlphaComponent(0.38).setStroke()
            path.lineWidth = 1.5
            path.stroke()
            let label = NSAttributedString(string: region.module, attributes: [.font: font, .foregroundColor: color])
            let size = label.size()
            label.draw(at: NSPoint(x: rect.minX + 6, y: rect.minY - size.height - 4))
        }
    }

    private func viewRect(at nodeIndex: Int, in index: DrawIndex) -> NSRect {
        let origin = worldToView(index.positions[nodeIndex])
        let size = index.sizes[nodeIndex]
        return NSRect(x: origin.x, y: origin.y, width: size.width * zoom, height: size.height * zoom)
    }

    /// The curve of an edge between two drawn nodes, or `nil` when it does not reach the view.
    private func edgeCurve(_ edgeIndex: Int, from: Int, to: Int, index: DrawIndex) -> EdgeCurve? {
        let curve: EdgeCurve
        if usesPortCards {
            let start = worldToView(index.anchors[edgeIndex * 2]), end = worldToView(index.anchors[edgeIndex * 2 + 1])
            let controls = CardGeometry.wireControls(from: start, to: end, minimumReach: 40 * zoom)
            curve = EdgeCurve(p1: start, c1: controls.0, c2: controls.1, p2: end)
        } else {
            curve = callEdgeCurve(viewRect(at: from, in: index), viewRect(at: to, in: index))
        }
        guard Self.curveBounds(curve.p1, curve.c1, curve.c2, curve.p2).insetBy(dx: -40, dy: -20).intersects(bounds) else { return nil }
        return curve
    }

    /// Colors with an alpha, resolved once per frame: deriving a system color's variant per edge is slow.
    private struct AlphaColorCache {
        private struct Key: Hashable {
            let color: ObjectIdentifier
            let alpha: CGFloat?
        }
        /// The source color is kept so its identifier stays unique while the cache lives.
        private var colors: [Key: (source: NSColor, result: NSColor)] = [:]

        mutating func color(_ color: NSColor, alpha: CGFloat?) -> NSColor {
            let key = Key(color: ObjectIdentifier(color), alpha: alpha)
            if let cached = colors[key] { return cached.result }
            let resolved = color.usingColorSpace(.sRGB) ?? color
            let result = alpha.map { resolved.withAlphaComponent($0) } ?? resolved
            colors[key] = (color, result)
            return result
        }
    }

    /// The curve between two node rectangles in view coordinates.
    private func callEdgeCurve(_ r1: NSRect, _ r2: NSRect) -> EdgeCurve {
        let p1: NSPoint
        let p2: NSPoint
        let dx = r2.midX - r1.midX
        if nodeStyle == .symbols && !graphStudioStyle {
            let rad = 26 * zoom
            let c1Center = NSPoint(x: r1.midX, y: r1.minY + 26 * zoom)
            let c2Center = NSPoint(x: r2.midX, y: r2.minY + 26 * zoom)
            let ang = atan2(c2Center.y - c1Center.y, c2Center.x - c1Center.x)
            p1 = NSPoint(x: c1Center.x + cos(ang) * rad, y: c1Center.y + sin(ang) * rad)
            p2 = NSPoint(x: c2Center.x - cos(ang) * rad, y: c2Center.y - sin(ang) * rad)
        } else if abs(dx) > r1.width * 0.6 {
            p1 = NSPoint(x: dx > 0 ? r1.maxX : r1.minX, y: r1.midY)
            p2 = NSPoint(x: dx > 0 ? r2.minX : r2.maxX, y: r2.midY)
        } else {
            let dy = r2.midY - r1.midY
            p1 = NSPoint(x: r1.midX, y: dy > 0 ? r1.maxY : r1.minY)
            p2 = NSPoint(x: r2.midX, y: dy > 0 ? r2.minY : r2.maxY)
        }

        let ctrlOffset = max(32 * zoom, abs(p2.x - p1.x) * 0.44)
        let c1: NSPoint
        let c2: NSPoint
        if abs(dx) > r1.width * 0.6 {
            let dir: CGFloat = dx > 0 ? 1 : -1
            c1 = NSPoint(x: p1.x + ctrlOffset * dir, y: p1.y)
            c2 = NSPoint(x: p2.x - ctrlOffset * dir, y: p2.y)
        } else {
            c1 = NSPoint(x: p1.x + 28 * zoom, y: (p1.y + p2.y) * 0.5)
            c2 = NSPoint(x: p2.x + 28 * zoom, y: (p1.y + p2.y) * 0.5)
        }
        return EdgeCurve(p1: p1, c1: c1, c2: c2, p2: p2)
    }

    private func drawCallEdge(_ curve: EdgeCurve, color: NSColor, lineWidth: CGFloat, label: String?, pillAccent: NSColor? = nil) {
        let p1 = curve.p1, c1 = curve.c1, c2 = curve.c2, p2 = curve.p2
        let path = NSBezierPath()
        path.move(to: p1)
        path.curve(to: p2, controlPoint1: c1, controlPoint2: c2)
        path.lineWidth = lineWidth
        path.lineCapStyle = .round
        color.setStroke()
        path.stroke()

        if graphStudioStyle {
            let diameter = max(4, 7 * zoom)
            for point in [p1, p2] {
                color.setFill()
                NSBezierPath(ovalIn: NSRect(x: point.x - diameter / 2, y: point.y - diameter / 2,
                                            width: diameter, height: diameter)).fill()
            }
        }

        // Stroked open chevron arrowhead (clean, thin, translucent)
        let angle = atan2(p2.y - c2.y, p2.x - c2.x)
        let aLen = max(4.5, 7.0 * zoom)
        let chevron = NSBezierPath()
        chevron.move(to: NSPoint(x: p2.x - aLen * cos(angle - .pi / 5.5), y: p2.y - aLen * sin(angle - .pi / 5.5)))
        chevron.line(to: p2)
        chevron.line(to: NSPoint(x: p2.x - aLen * cos(angle + .pi / 5.5), y: p2.y - aLen * sin(angle + .pi / 5.5)))
        chevron.lineWidth = max(1.0, lineWidth * 1.05)
        chevron.lineCapStyle = .round
        chevron.lineJoinStyle = .round
        color.setStroke()
        chevron.stroke()

        if let label {
            // Cubic Bezier midpoint at t = 0.5 — frosted translucent pill with thin colored stroke
            let mx = 0.125 * p1.x + 0.375 * c1.x + 0.375 * c2.x + 0.125 * p2.x
            let my = 0.125 * p1.y + 0.375 * c1.y + 0.375 * c2.y + 0.125 * p2.y
            let accent = pillAccent ?? color
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: max(7.5, 9.2 * zoom), weight: .semibold),
                .foregroundColor: accent.withAlphaComponent(0.95),
            ]
            let sz = (label as NSString).size(withAttributes: attrs)
            let pillRect = NSRect(x: mx - sz.width / 2 - 6, y: my - sz.height / 2 - 2, width: sz.width + 12, height: sz.height + 4)
            let pill = NSBezierPath(roundedRect: pillRect, xRadius: pillRect.height / 2, yRadius: pillRect.height / 2)
            NSColor.windowBackgroundColor.withAlphaComponent(0.84).setFill()
            pill.fill()
            accent.withAlphaComponent(0.55).setStroke()
            pill.lineWidth = 0.9
            pill.stroke()
            NSAttributedString(string: label, attributes: attrs)
                .draw(at: NSPoint(x: pillRect.minX + 6, y: pillRect.minY + 1.5))
        }
    }

    private func drawCallNode(
        _ node: CallMapNode,
        isSelected: Bool,
        isUpstream: Bool,
        isDownstream: Bool,
        isPreset: Bool,
        isSearchMatch: Bool,
        isHovered: Bool,
        dimmed: Bool
    ) {
        if graphStudioStyle {
            // Off-screen nodes cost nothing; on-screen ones are cached images (shadow, icon and text drawn once).
            guard viewRect(for: node).insetBy(dx: -30 * zoom - 10, dy: -30 * zoom - 10).intersects(bounds) else { return }
        }
        if graphStudioStyle && nodeStyle == .symbols {
            let highlighted = isSearchMatch || isHovered
            drawNodeSprite(node, key: spriteKey(node, selected: isSelected, highlighted: highlighted, dimmed: dimmed), pad: 22 * zoom + 2) {
                drawStudioNode(node, selected: isSelected, highlighted: highlighted, dimmed: dimmed)
            }
            return
        }
        if graphStudioStyle && nodeStyle == .compact {
            let highlighted = isSearchMatch || isHovered
            drawNodeSprite(node, key: spriteKey(node, selected: isSelected, highlighted: highlighted, dimmed: dimmed), pad: 22 * zoom + 2) {
                drawCompactNode(node, selected: isSelected, highlighted: highlighted, dimmed: dimmed)
            }
            return
        }
        if usesPortCards {
            let highlighted = isSearchMatch || isHovered
            drawNodeSprite(node, key: spriteKey(node, selected: isSelected, highlighted: highlighted, dimmed: dimmed), pad: 22 * zoom + 5) {
                drawPortCard(node, selected: isSelected, highlighted: highlighted, dimmed: dimmed)
            }
            drawPortCardOverlay(node, hovered: isHovered, dimmed: dimmed)
            return
        }
        if nodeStyle == .symbols {
            drawSymbolNode(
                node,
                isSelected: isSelected,
                isUpstream: isUpstream,
                isDownstream: isDownstream,
                isPreset: isPreset,
                isSearchMatch: isSearchMatch,
                isHovered: isHovered,
                dimmed: dimmed
            )
            return
        }
        let rect = viewRect(for: node)
        let radius = max(5, 8 * zoom)
        let alpha: CGFloat = dimmed ? 0.25 : 1.0

        let ringColor: NSColor
        if isSelected {
            ringColor = .white
        } else if isUpstream {
            ringColor = .systemCyan
        } else if isDownstream {
            ringColor = .systemGreen
        } else if isSearchMatch {
            ringColor = .systemYellow
        } else if isPreset {
            ringColor = .systemOrange
        } else {
            ringColor = node.color
        }

        if isSelected || isSearchMatch {
            let glow = NSBezierPath(roundedRect: rect.insetBy(dx: -4 * zoom, dy: -4 * zoom), xRadius: radius + 3, yRadius: radius + 3)
            ringColor.withAlphaComponent(0.28).setFill()
            glow.fill()
        }

        let box = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        let fillTint = isSelected
            ? node.color.withAlphaComponent(0.28)
            : (isUpstream || isDownstream || isPreset
                ? ringColor.withAlphaComponent(0.14)
                : NSColor.windowBackgroundColor.withAlphaComponent(alpha))
        fillTint.setFill()
        box.fill()

        // Left colored layer accent strip
        let stripRect = NSRect(x: rect.minX, y: rect.minY, width: max(3, 5 * zoom), height: rect.height)
        NSGraphicsContext.saveGraphicsState()
        box.addClip()
        node.color.withAlphaComponent(alpha).setFill()
        stripRect.fill()
        NSGraphicsContext.restoreGraphicsState()

        let strokeWidth: CGFloat = isSelected ? 2.6 : ((isUpstream || isDownstream || isPreset || isHovered) ? 1.8 : 1.0)
        ringColor.withAlphaComponent(dimmed ? 0.22 : (isSelected ? 1.0 : 0.78)).setStroke()
        box.lineWidth = strokeWidth
        box.stroke()

        // Text inside box
        let padX = max(6, 11 * zoom)
        let truncStyle = NSMutableParagraphStyle()
        truncStyle.lineBreakMode = .byTruncatingTail
        let titleFont = NSFont.monospacedSystemFont(ofSize: max(6.8, 11.2 * zoom), weight: .bold)
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: titleFont,
            .foregroundColor: NSColor.labelColor.withAlphaComponent(alpha),
            .paragraphStyle: truncStyle,
        ]
        var titleX = rect.minX + padX
        if node.symbolOverride != nil,
           let icon = NSImage(systemSymbolName: node.sfSymbolName, accessibilityDescription: node.title)
                ?? NSImage(systemSymbolName: "questionmark.square.dashed", accessibilityDescription: node.title) {
            let size = max(8, 14 * zoom)
            let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: .semibold)
                .applying(.init(paletteColors: [node.color]))
            icon.withSymbolConfiguration(configuration)?.draw(
                in: NSRect(x: titleX, y: rect.minY + 7 * zoom, width: size, height: size),
                from: .zero, operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: nil)
            titleX += size + 4 * zoom
        }
        NSAttributedString(string: node.title, attributes: titleAttrs)
            .draw(in: NSRect(x: titleX, y: rect.minY + 7 * zoom, width: max(0, rect.maxX - titleX - 6), height: 18 * zoom))

        let subAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: max(6.2, 9.8 * zoom), weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor.withAlphaComponent(alpha),
            .paragraphStyle: truncStyle,
        ]
        NSAttributedString(string: node.subtitle, attributes: subAttrs)
            .draw(in: NSRect(x: rect.minX + padX, y: rect.minY + 27 * zoom, width: rect.width - padX - 6, height: 15 * zoom))

        // Bottom perf pill
        let perfAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: max(6.0, 9.0 * zoom), weight: .semibold),
            .foregroundColor: ringColor.withAlphaComponent(alpha),
            .paragraphStyle: truncStyle,
        ]
        NSAttributedString(string: node.perfBadge, attributes: perfAttrs)
            .draw(in: NSRect(x: rect.minX + padX, y: rect.maxY - 20 * zoom, width: rect.width - padX - 6, height: 14 * zoom))

        // Role badge when in active selection chain
        if isSelected || isUpstream || isDownstream {
            let role = isSelected ? "SELECTED" : (isUpstream ? "CALLER" : "CALLEE")
            let roleColor: NSColor = isSelected ? node.color : (isUpstream ? .systemCyan : .systemGreen)
            let bAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: max(6.5, 8.5 * zoom), weight: .bold),
                .foregroundColor: NSColor.white,
            ]
            let bSize = (role as NSString).size(withAttributes: bAttrs)
            let bw = bSize.width + 8
            let bh = bSize.height + 3
            let bRect = NSRect(x: rect.maxX - bw - 5, y: rect.maxY - bh - 4, width: bw, height: bh)
            let bp = NSBezierPath(roundedRect: bRect, xRadius: 4, yRadius: 4)
            roleColor.setFill()
            bp.fill()
            NSAttributedString(string: role, attributes: bAttrs)
                .draw(at: NSPoint(x: bRect.minX + 4, y: bRect.minY + 1))
        }
    }

    /// The box around a cubic Bézier: its control polygon holds the whole curve.
    static func curveBounds(_ p1: NSPoint, _ c1: NSPoint, _ c2: NSPoint, _ p2: NSPoint) -> NSRect {
        let xs = [p1.x, c1.x, c2.x, p2.x], ys = [p1.y, c1.y, c2.y, p2.y]
        let minX = xs.min()!, minY = ys.min()!
        return NSRect(x: minX, y: minY, width: xs.max()! - minX, height: ys.max()! - minY)
    }

    /// A link in the Cards view: from a row's right anchor (or the header's) to a row's left anchor.
    private func drawPortEdge(_ curve: EdgeCurve, color: NSColor, lineWidth: CGFloat, label: String?) {
        let start = curve.p1, end = curve.p2
        let (c1, c2) = drawWire(from: start, to: end, color: color, lineWidth: lineWidth, dashed: false)
        guard let label else { return }
        let mid = NSPoint(x: 0.125 * start.x + 0.375 * c1.x + 0.375 * c2.x + 0.125 * end.x,
                          y: 0.125 * start.y + 0.375 * c1.y + 0.375 * c2.y + 0.125 * end.y)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: max(7.5, 9.5 * zoom), weight: .medium),
            .foregroundColor: StudioTheme.ink.withAlphaComponent(0.9),
        ]
        let size = (label as NSString).size(withAttributes: attributes)
        let pill = NSRect(x: mid.x - size.width / 2 - 7, y: mid.y - size.height / 2 - 2, width: size.width + 14, height: size.height + 4)
        StudioTheme.panel.setFill()
        NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
        NSAttributedString(string: label, attributes: attributes).draw(at: NSPoint(x: pill.minX + 7, y: pill.minY + 2))
    }

    /// A cubic Bézier that leaves `start` to the right and arrives at `end` from the left; returns its control points.
    @discardableResult
    private func drawWire(from start: NSPoint, to end: NSPoint, color: NSColor, lineWidth: CGFloat, dashed: Bool) -> (NSPoint, NSPoint) {
        let (c1, c2) = CardGeometry.wireControls(from: start, to: end, minimumReach: 40 * zoom)
        let path = NSBezierPath()
        path.move(to: start)
        path.curve(to: end, controlPoint1: c1, controlPoint2: c2)
        path.lineWidth = lineWidth
        path.lineCapStyle = .round
        if dashed { path.setLineDash([5 * zoom, 4 * zoom], count: 2, phase: 0) }
        color.setStroke()
        path.stroke()
        return (c1, c2)
    }

    /// A card with a header (symbol, name, type) and one row per member, parameter or port, each with anchors.
    private func drawPortCard(_ node: CallMapNode, selected: Bool, highlighted: Bool, dimmed: Bool) {
        let rect = viewRect(for: node)
        let alpha: CGFloat = dimmed ? 0.45 : 1
        let radius = max(4, 12 * zoom)
        let box = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = (selected ? node.color.withAlphaComponent(0.5) : NSColor.black.withAlphaComponent(0.45)).withAlphaComponent(alpha * 0.6)
        shadow.shadowBlurRadius = (selected ? 18 : 10) * zoom
        shadow.shadowOffset = NSSize(width: 0, height: selected ? 0 : 3 * zoom)
        shadow.set()
        (StudioTheme.blend(node.color, with: StudioTheme.node, 0.9))
            .withAlphaComponent(0.97 * alpha).setFill()
        box.fill()
        NSGraphicsContext.restoreGraphicsState()
        node.color.withAlphaComponent((selected ? 1 : highlighted ? 0.85 : 0.45) * alpha).setStroke()
        box.lineWidth = max(1, (selected ? 2 : 1.1) * zoom)
        box.stroke()

        let showsText = zoom >= 0.3
        let header = NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: CardGeometry.headerHeight * zoom)
        if showsText {
            let iconSize = 15 * zoom
            if let image = NSImage(systemSymbolName: node.sfSymbolName, accessibilityDescription: node.title) {
                let config = NSImage.SymbolConfiguration(pointSize: iconSize, weight: .semibold).applying(.init(paletteColors: [node.color]))
                image.withSymbolConfiguration(config)?.draw(
                    in: NSRect(x: header.minX + 12 * zoom, y: header.midY - iconSize / 2, width: iconSize, height: iconSize),
                    from: .zero, operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: nil)
            }
            let truncating = NSMutableParagraphStyle()
            truncating.lineBreakMode = .byTruncatingTail
            let typeAttributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 10 * zoom, weight: .medium),
                .foregroundColor: node.color.withAlphaComponent(0.9 * alpha),
            ]
            let typeWidth = min(header.width * 0.4, (node.subtitle as NSString).size(withAttributes: typeAttributes).width + 2)
            NSAttributedString(string: node.subtitle, attributes: typeAttributes)
                .draw(in: NSRect(x: header.maxX - 12 * zoom - typeWidth, y: header.midY - 7 * zoom, width: typeWidth, height: 14 * zoom))
            let titleX = header.minX + 34 * zoom
            NSAttributedString(string: node.title, attributes: [
                .font: NSFont.systemFont(ofSize: 13 * zoom, weight: .semibold),
                .foregroundColor: StudioTheme.ink.withAlphaComponent(0.95 * alpha), .paragraphStyle: truncating,
            ]).draw(in: NSRect(x: titleX, y: header.midY - 8.5 * zoom, width: max(0, header.maxX - 18 * zoom - typeWidth - titleX), height: 18 * zoom))
        }

        let shown = cardPorts.shownPorts(of: node.id)
        let rowAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11 * zoom), .foregroundColor: StudioTheme.ink.withAlphaComponent(0.78 * alpha),
        ]
        let detailAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10 * zoom), .foregroundColor: StudioTheme.ink.withAlphaComponent(0.38 * alpha),
        ]
        if !shown.ports.isEmpty || shown.hidden > 0 {
            StudioTheme.ink.withAlphaComponent(0.07 * alpha).setFill()
            NSRect(x: rect.minX + 10 * zoom, y: header.maxY - 0.5, width: rect.width - 20 * zoom, height: max(0.5, zoom * 0.8)).fill()
        }
        for (row, port) in shown.ports.enumerated() {
            let rowRect = CardGeometry.rowRect(origin: node.position, row: row)
            let viewRow = NSRect(origin: worldToView(rowRect.origin), size: NSSize(width: rowRect.width * zoom, height: rowRect.height * zoom))
            guard showsText else { continue }
            let detailWidth = min(viewRow.width * 0.38, (port.detail as NSString).size(withAttributes: detailAttributes).width + 2)
            NSAttributedString(string: port.detail, attributes: detailAttributes)
                .draw(in: NSRect(x: viewRow.maxX - 16 * zoom - detailWidth, y: viewRow.midY - 6.5 * zoom, width: detailWidth, height: 14 * zoom))
            let truncating = NSMutableParagraphStyle()
            truncating.lineBreakMode = .byTruncatingTail
            var attributes = rowAttributes
            attributes[.paragraphStyle] = truncating
            NSAttributedString(string: port.title, attributes: attributes)
                .draw(in: NSRect(x: viewRow.minX + 16 * zoom, y: viewRow.midY - 7 * zoom,
                                 width: max(0, viewRow.width - 40 * zoom - detailWidth), height: 15 * zoom))
        }
        if shown.hidden > 0, showsText {
            let more = CardGeometry.rowRect(origin: node.position, row: shown.ports.count)
            let origin = worldToView(NSPoint(x: more.minX + 16, y: more.midY - 7))
            NSAttributedString(string: "\(shown.hidden) more", attributes: detailAttributes).draw(at: origin)
        }
        if cardPorts.addsPorts.contains(node.id) {
            let button = CardGeometry.addButtonRect(origin: node.position, rows: CardGeometry.rowCount(cardPorts, node.id))
            let center = worldToView(NSPoint(x: button.midX, y: button.midY))
            let size = 9 * zoom
            node.color.withAlphaComponent(0.9 * alpha).setFill()
            NSBezierPath(ovalIn: NSRect(x: center.x - size, y: center.y - size, width: size * 2, height: size * 2)).fill()
            NSColor.white.setStroke()
            let plus = NSBezierPath()
            plus.move(to: NSPoint(x: center.x - size * 0.45, y: center.y))
            plus.line(to: NSPoint(x: center.x + size * 0.45, y: center.y))
            plus.move(to: NSPoint(x: center.x, y: center.y - size * 0.45))
            plus.line(to: NSPoint(x: center.x, y: center.y + size * 0.45))
            plus.lineWidth = max(1, 1.6 * zoom)
            plus.lineCapStyle = .round
            plus.stroke()
        }
    }

    /// What changes with the pointer over a cached card: the hovered row and the anchors.
    private func drawPortCardOverlay(_ node: CallMapNode, hovered: Bool, dimmed: Bool) {
        if let anchor = hoveredAnchor, anchor.nodeID == node.id, let row = cardPorts.rowIndex(of: anchor.port, in: node.id) {
            let rowRect = CardGeometry.rowRect(origin: node.position, row: row)
            let viewRow = NSRect(origin: worldToView(rowRect.origin), size: NSSize(width: rowRect.width * zoom, height: rowRect.height * zoom))
            node.color.withAlphaComponent(0.14).setFill()
            NSBezierPath(roundedRect: viewRow.insetBy(dx: 6 * zoom, dy: 2 * zoom), xRadius: 5 * zoom, yRadius: 5 * zoom).fill()
        }
        drawAnchors(of: node, hovered: hovered, alpha: dimmed ? 0.45 : 1)
    }

    // MARK: Node sprites

    /// Everything a cached node image depends on.
    private struct NodeSpriteKey: Hashable {
        let style: CallMapNodeStyle
        let cards: Bool
        let title: String
        let subtitle: String
        let symbol: String
        let color: NSColor
        let selected: Bool
        let highlighted: Bool
        let dimmed: Bool
        let zoom: CGFloat
        let scale: CGFloat
        let ports: [CardPort]
        let addsPort: Bool
    }

    private var nodeSprites: [String: (key: NodeSpriteKey, image: CGImage)] = [:]
    private var spritesDrawn: Set<String> = []
    /// Node images rendered so far; a frame that only pans renders none.
    private(set) var nodeSpriteRenderCount = 0

    private var deviceScale: CGFloat {
        max(1, abs(NSGraphicsContext.current?.cgContext.userSpaceToDeviceSpaceTransform.a ?? 1).rounded())
    }

    private func spriteKey(_ node: CallMapNode, selected: Bool, highlighted: Bool, dimmed: Bool) -> NodeSpriteKey {
        let cards = usesPortCards
        return NodeSpriteKey(style: nodeStyle, cards: cards, title: node.title, subtitle: node.subtitle, symbol: node.sfSymbolName, color: node.color,
                             selected: selected, highlighted: highlighted, dimmed: dimmed, zoom: zoom, scale: deviceScale,
                             ports: cards ? cardPorts.ports(of: node.id) : [],
                             addsPort: cards && cardPorts.addsPorts.contains(node.id))
    }

    /// Draws a node from its cached image, rendering it with `render` (which draws in view coordinates) when the
    /// node or the zoom changed. The image lands on whole device pixels, so it is copied, not resampled.
    private func drawNodeSprite(_ node: CallMapNode, key: NodeSpriteKey, pad: CGFloat, render: () -> Void) {
        guard let context = NSGraphicsContext.current?.cgContext else { render(); return }
        let rect = viewRect(for: node).insetBy(dx: -pad, dy: -pad)
        let scale = key.scale
        spritesDrawn.insert(node.id)
        let image: CGImage
        if let cached = nodeSprites[node.id], cached.key == key {
            image = cached.image
        } else {
            let width = Int((rect.width * scale).rounded(.up)), height = Int((rect.height * scale).rounded(.up))
            guard width > 0, height > 0, width * height <= 6_000_000,
                  let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: context.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { render(); return }
            bitmap.translateBy(x: 0, y: CGFloat(height))
            bitmap.scaleBy(x: scale, y: -scale)
            bitmap.translateBy(x: -rect.minX, y: -rect.minY)
            let previous = NSGraphicsContext.current
            NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: true)
            render()
            NSGraphicsContext.current = previous
            guard let made = bitmap.makeImage() else { render(); return }
            image = made
            nodeSprites[node.id] = (key, made)
            nodeSpriteRenderCount += 1
        }
        let origin = NSPoint(x: (rect.minX * scale).rounded() / scale, y: (rect.minY * scale).rounded() / scale)
        let size = NSSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        context.saveGState()
        context.translateBy(x: origin.x, y: origin.y + size.height)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: size))
        context.restoreGState()
    }

    /// Keeps the cache to the nodes on screen once it grows.
    private func trimNodeSprites() {
        if nodeSprites.count > 600 { nodeSprites = nodeSprites.filter { spritesDrawn.contains($0.key) } }
        spritesDrawn.removeAll(keepingCapacity: true)
    }

    /// The anchor circles of a card: all of them while the card is hovered, wired ones always, and the left ones
    /// while a wire is being dragged.
    private func drawAnchors(of node: CallMapNode, hovered: Bool, alpha: CGFloat) {
        let ports: [String?] = [nil] + cardPorts.shownPorts(of: node.id).ports.map(\.id)
        let wiring = wire
        for (offset, port) in ports.enumerated() {
            for side in [CardAnchorSide.input, .output] {
                let anchor = CardAnchor(nodeID: node.id, port: port, side: side)
                let linked = cardPorts.linkedAnchors.contains(anchor)
                let isTarget = wiring.map { side == .input && CardPortLayout.canConnect($0.source, anchor, existing: edges) } ?? false
                let isSnapped = wiring?.snapped == anchor
                let isSource = wiring?.source == anchor
                guard hovered || linked || isTarget || isSource || anchor == hoveredAnchor else { continue }
                let world = CardGeometry.anchorPoint(origin: node.position, row: offset == 0 ? nil : offset - 1, side: side)
                let center = worldToView(world)
                let r = (isSnapped || anchor == hoveredAnchor ? 5.5 : 4) * max(0.6, zoom)
                let circle = NSBezierPath(ovalIn: NSRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
                if isSnapped {
                    NSGraphicsContext.saveGraphicsState()
                    let glow = NSShadow()
                    glow.shadowColor = node.color
                    glow.shadowBlurRadius = 8 * zoom
                    glow.set()
                    node.color.setFill()
                    circle.fill()
                    NSGraphicsContext.restoreGraphicsState()
                } else if linked || isSource {
                    node.color.withAlphaComponent(alpha).setFill()
                    circle.fill()
                } else {
                    StudioTheme.node.setFill()
                    circle.fill()
                }
                node.color.withAlphaComponent((isTarget || hovered ? 0.95 : 0.7) * alpha).setStroke()
                circle.lineWidth = max(1, 1.4 * zoom)
                circle.stroke()
            }
        }
    }

    private func drawStudioNode(_ node: CallMapNode, selected: Bool, highlighted: Bool, dimmed: Bool) {
        let rect = viewRect(for: node)
        let alpha: CGFloat = dimmed ? 0.55 : 1
        let radius = max(4, 12 * zoom)
        let box = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = node.color.withAlphaComponent((selected ? 0.55 : 0.32) * alpha)
        shadow.shadowBlurRadius = (selected ? 18 : 12) * zoom
        shadow.shadowOffset = .zero
        shadow.set()
        node.color.withAlphaComponent(0.20 * alpha).setFill()
        box.fill()
        NSGraphicsContext.restoreGraphicsState()
        node.color.withAlphaComponent((selected || highlighted ? 1 : 0.8) * alpha).setStroke()
        box.lineWidth = max(1, (selected ? 2.2 : 1.4) * zoom)
        box.stroke()

        if let image = NSImage(systemSymbolName: node.sfSymbolName, accessibilityDescription: node.title)
            ?? NSImage(systemSymbolName: "questionmark.square.dashed", accessibilityDescription: node.title) {
            let size = max(10, 36 * zoom)
            let config = NSImage.SymbolConfiguration(pointSize: size, weight: .medium)
                .applying(.init(paletteColors: [node.color]))
            image.withSymbolConfiguration(config)?.draw(
                in: NSRect(x: rect.midX - size / 2, y: rect.minY + 22 * zoom, width: size, height: size),
                from: .zero, operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: nil)
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingTail
        let title: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: max(7, 14 * zoom), weight: .semibold),
            .foregroundColor: StudioTheme.ink.withAlphaComponent(alpha), .paragraphStyle: paragraph,
        ]
        let subtitle: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: max(6, 10 * zoom)),
            .foregroundColor: node.color.withAlphaComponent(alpha), .paragraphStyle: paragraph,
        ]
        NSAttributedString(string: node.title, attributes: title)
            .draw(in: NSRect(x: rect.minX + 5 * zoom, y: rect.minY + 78 * zoom,
                             width: max(0, rect.width - 10 * zoom), height: 20 * zoom))
        NSAttributedString(string: node.subtitle, attributes: subtitle)
            .draw(in: NSRect(x: rect.minX + 5 * zoom, y: rect.minY + 100 * zoom,
                             width: max(0, rect.width - 10 * zoom), height: 15 * zoom))
    }

    /// The Canvas card: a tinted symbol tile on the left, the name and the type on the right.
    private func drawCompactNode(_ node: CallMapNode, selected: Bool, highlighted: Bool, dimmed: Bool) {
        let rect = viewRect(for: node)
        let alpha: CGFloat = dimmed ? 0.55 : 1
        let radius = max(4, 12 * zoom)
        let box = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        NSGraphicsContext.saveGraphicsState()
        if selected || highlighted {
            let shadow = NSShadow()
            shadow.shadowColor = node.color.withAlphaComponent((selected ? 0.5 : 0.3) * alpha)
            shadow.shadowBlurRadius = (selected ? 16 : 10) * zoom
            shadow.shadowOffset = .zero
            shadow.set()
        }
        node.color.blended(withFraction: 0.86, of: StudioTheme.node)?
            .withAlphaComponent(alpha).setFill()
        box.fill()
        NSGraphicsContext.restoreGraphicsState()
        (selected || highlighted ? node.color : StudioTheme.ink.withAlphaComponent(0.12))
            .withAlphaComponent((selected || highlighted ? 1 : 0.12) * alpha).setStroke()
        box.lineWidth = max(1, (selected ? 2 : 1) * zoom)
        box.stroke()

        let tileSide = 36 * zoom
        let tile = NSRect(x: rect.minX + 12 * zoom, y: rect.midY - tileSide / 2, width: tileSide, height: tileSide)
        let tilePath = NSBezierPath(roundedRect: tile, xRadius: 9 * zoom, yRadius: 9 * zoom)
        node.color.withAlphaComponent(0.20 * alpha).setFill()
        tilePath.fill()
        node.color.withAlphaComponent(0.45 * alpha).setStroke()
        tilePath.lineWidth = max(0.5, zoom)
        tilePath.stroke()
        if let image = NSImage(systemSymbolName: node.sfSymbolName, accessibilityDescription: node.title)
            ?? NSImage(systemSymbolName: "questionmark.square.dashed", accessibilityDescription: node.title) {
            let size = max(6, 17 * zoom)
            let config = NSImage.SymbolConfiguration(pointSize: size, weight: .medium)
                .applying(.init(paletteColors: [node.color]))
            if let symbol = image.withSymbolConfiguration(config) {
                let fitted = symbol.size
                symbol.draw(in: NSRect(x: tile.midX - fitted.width / 2, y: tile.midY - fitted.height / 2,
                                       width: fitted.width, height: fitted.height),
                            from: .zero, operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: nil)
            }
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let textX = tile.maxX + 10 * zoom
        let textWidth = max(0, rect.maxX - 12 * zoom - textX)
        NSAttributedString(string: node.title, attributes: [
            .font: NSFont.systemFont(ofSize: max(6, 13 * zoom), weight: .semibold),
            .foregroundColor: StudioTheme.ink.withAlphaComponent(0.95 * alpha), .paragraphStyle: paragraph,
        ]).draw(in: NSRect(x: textX, y: rect.midY - 17 * zoom, width: textWidth, height: 18 * zoom))
        NSAttributedString(string: node.subtitle, attributes: [
            .font: NSFont.systemFont(ofSize: max(5, 10.5 * zoom)),
            .foregroundColor: node.color.withAlphaComponent(0.9 * alpha), .paragraphStyle: paragraph,
        ]).draw(in: NSRect(x: textX, y: rect.midY + 2 * zoom, width: textWidth, height: 15 * zoom))
    }

    private func drawSymbolNode(
        _ node: CallMapNode,
        isSelected: Bool,
        isUpstream: Bool,
        isDownstream: Bool,
        isPreset: Bool,
        isSearchMatch: Bool,
        isHovered: Bool,
        dimmed: Bool
    ) {
        let rect = viewRect(for: node)
        let alpha: CGFloat = dimmed ? 0.24 : 1.0

        let ringColor: NSColor
        if isSelected {
            ringColor = .white
        } else if isUpstream {
            ringColor = .systemCyan
        } else if isDownstream {
            ringColor = .systemGreen
        } else if isSearchMatch {
            ringColor = .systemYellow
        } else if isPreset {
            ringColor = .systemOrange
        } else {
            ringColor = node.color
        }

        let badgeDia = 48 * zoom
        let badgeRect = NSRect(
            x: rect.midX - badgeDia * 0.5,
            y: rect.minY + 2 * zoom,
            width: badgeDia,
            height: badgeDia
        )

        // Outer glow when selected or matched
        if isSelected || isSearchMatch || isHovered {
            let glow = NSBezierPath(roundedRect: badgeRect.insetBy(dx: -5 * zoom, dy: -5 * zoom), xRadius: (badgeDia * 0.34) + 3, yRadius: (badgeDia * 0.34) + 3)
            ringColor.withAlphaComponent(isSelected ? 0.34 : 0.20).setFill()
            glow.fill()
        }

        // Squircle icon container
        let squircle = NSBezierPath(roundedRect: badgeRect, xRadius: badgeDia * 0.30, yRadius: badgeDia * 0.30)
        let bgColor = isSelected
            ? node.color.withAlphaComponent(0.92)
            : node.color.withAlphaComponent(dimmed ? 0.14 : (isUpstream || isDownstream ? 0.36 : 0.22))
        bgColor.setFill()
        squircle.fill()

        ringColor.withAlphaComponent(dimmed ? 0.25 : (isSelected ? 1.0 : 0.85)).setStroke()
        squircle.lineWidth = isSelected ? 2.6 : ((isUpstream || isDownstream || isHovered) ? 1.9 : 1.2)
        squircle.stroke()

        // Crisp SF Symbol centered inside the squircle
        if let baseImg = NSImage(systemSymbolName: node.sfSymbolName, accessibilityDescription: node.title)
            ?? NSImage(systemSymbolName: "questionmark.square.dashed", accessibilityDescription: node.title) {
            let ptSize = max(10, 21 * zoom)
            let symColor: NSColor = isSelected ? .white : ringColor.withAlphaComponent(alpha)
            let cfg = NSImage.SymbolConfiguration(pointSize: ptSize, weight: .semibold)
                .applying(.init(paletteColors: [symColor]))
            if let tinted = baseImg.withSymbolConfiguration(cfg) {
                let sz = tinted.size
                let drawRect = NSRect(
                    x: badgeRect.midX - sz.width * 0.5,
                    y: badgeRect.midY - sz.height * 0.5,
                    width: sz.width,
                    height: sz.height
                )
                tinted.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: nil)
            }
        }

        // Frosted title pill beneath the icon
        let truncStyle = NSMutableParagraphStyle()
        truncStyle.alignment = .center
        truncStyle.lineBreakMode = .byTruncatingTail
        let fontSize = max(6.8, 10.5 * zoom)
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: fontSize, weight: isSelected ? .bold : .semibold),
            .foregroundColor: NSColor.labelColor.withAlphaComponent(alpha),
            .paragraphStyle: truncStyle,
        ]
        let pillH = max(13, 18 * zoom)
        let pillRect = NSRect(x: rect.minX + 4 * zoom, y: badgeRect.maxY + 4 * zoom, width: rect.width - 8 * zoom, height: pillH)
        let pillPath = NSBezierPath(roundedRect: pillRect, xRadius: pillH * 0.38, yRadius: pillH * 0.38)
        NSColor.windowBackgroundColor.withAlphaComponent(dimmed ? 0.45 : 0.88).setFill()
        pillPath.fill()
        if isSelected || isUpstream || isDownstream {
            ringColor.withAlphaComponent(0.65).setStroke()
            pillPath.lineWidth = 1.0
            pillPath.stroke()
        }
        NSAttributedString(string: node.title, attributes: titleAttrs)
            .draw(in: NSRect(x: pillRect.minX + 4, y: pillRect.minY + (pillH - fontSize * 1.25) * 0.5, width: pillRect.width - 8, height: fontSize * 1.4))

        // Role badge pill at top-right of squircle when active
        if isSelected || isUpstream || isDownstream {
            let role = isSelected ? "SEL" : (isUpstream ? "IN" : "OUT")
            let roleColor: NSColor = isSelected ? node.color : (isUpstream ? .systemCyan : .systemGreen)
            let bAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: max(6.0, 8.0 * zoom), weight: .bold),
                .foregroundColor: NSColor.white,
            ]
            let bSize = (role as NSString).size(withAttributes: bAttrs)
            let bw = bSize.width + 7
            let bh = bSize.height + 2
            let bRect = NSRect(x: badgeRect.maxX - bw * 0.65, y: badgeRect.minY - bh * 0.25, width: bw, height: bh)
            let bp = NSBezierPath(roundedRect: bRect, xRadius: bh * 0.5, yRadius: bh * 0.5)
            roleColor.setFill()
            bp.fill()
            NSAttributedString(string: role, attributes: bAttrs)
                .draw(at: NSPoint(x: bRect.minX + 3.5, y: bRect.minY + 1))
        }
    }

    private func drawInlinePopoverPreview(for node: CallMapNode) {
        let nr = viewRect(for: node)
        let cardW: CGFloat = 335
        let cardH: CGFloat = 248
        let cardX = min(bounds.width - cardW - 18, nr.maxX + 18)
        let cardY = max(16, min(bounds.height - cardH - 56, nr.midY - cardH * 0.45))
        let cardRect = NSRect(x: cardX, y: cardY, width: cardW, height: cardH)

        // Connector triangle pointing from popover to node
        let tri = NSBezierPath()
        let anchorY = max(cardRect.minY + 24, min(cardRect.maxY - 24, nr.midY))
        tri.move(to: NSPoint(x: cardRect.minX - 10, y: anchorY))
        tri.line(to: NSPoint(x: cardRect.minX + 1, y: anchorY - 8))
        tri.line(to: NSPoint(x: cardRect.minX + 1, y: anchorY + 8))
        tri.close()

        let shadow = NSShadow()
        shadow.shadowBlurRadius = 18
        shadow.shadowOffset = NSSize(width: 0, height: -5)
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.70)
        shadow.set()

        let bg = NSBezierPath(roundedRect: cardRect, xRadius: 10, yRadius: 10)
        StudioTheme.panel.setFill()
        bg.fill()
        tri.fill()
        NSShadow().set()

        node.color.withAlphaComponent(0.85).setStroke()
        bg.lineWidth = 1.6
        bg.stroke()

        // Content inside preview popover
        var y = cardRect.minY + 12
        let x = cardRect.minX + 14
        let w = cardRect.width - 28

        let badgeAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 9.5, weight: .bold),
            .foregroundColor: node.color,
        ]
        NSAttributedString(string: "\(node.layer.title.uppercased())  •  \(node.perfBadge)", attributes: badgeAttrs)
            .draw(in: NSRect(x: x, y: y, width: w, height: 14))
        y += 17

        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 13.5, weight: .bold),
            .foregroundColor: NSColor.white,
        ]
        NSAttributedString(string: node.title, attributes: titleAttrs)
            .draw(in: NSRect(x: x, y: y, width: w, height: 18))
        y += 20

        let midTrunc = NSMutableParagraphStyle()
        midTrunc.lineBreakMode = .byTruncatingMiddle
        let fileAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 9.5, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: midTrunc,
        ]
        NSAttributedString(string: node.filePath, attributes: fileAttrs)
            .draw(in: NSRect(x: x, y: y, width: w, height: 14))
        y += 18

        let bodyAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .regular),
            .foregroundColor: NSColor.labelColor,
        ]
        NSAttributedString(string: node.summary, attributes: bodyAttrs)
            .draw(in: NSRect(x: x, y: y, width: w, height: 58))
        y += 62

        let callers = directCallers(of: node.id)
        let callees = directCallees(of: node.id)
        let upLine = "Callers (\(callers.count)): " + (callers.isEmpty ? "Entry point" : callers.map(\.title).joined(separator: ", "))
        let downLine = "Callees (\(callees.count)): " + (callees.isEmpty ? "Leaf" : callees.map(\.title).joined(separator: ", "))

        NSAttributedString(string: upLine, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .semibold),
            .foregroundColor: NSColor.systemCyan,
        ]).draw(in: NSRect(x: x, y: y, width: w, height: 30))
        y += 32

        NSAttributedString(string: downLine, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .semibold),
            .foregroundColor: NSColor.systemGreen,
        ]).draw(in: NSRect(x: x, y: y, width: w, height: 34))
    }

    private func drawBottomHUD() {
        let hudH: CGFloat = graphStudioStyle ? 28 : 38
        let hudRect = NSRect(x: 10, y: bounds.height - hudH - 8, width: bounds.width - 20, height: hudH)
        let hud = NSBezierPath(roundedRect: hudRect, xRadius: 8, yRadius: 8)
        NSColor.windowBackgroundColor.withAlphaComponent(0.92).setFill()
        hud.fill()
        NSColor.separatorColor.setStroke()
        hud.lineWidth = 1
        hud.stroke()

        let textAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.labelColor,
        ]
        NSAttributedString(string: statusCaption, attributes: textAttrs)
            .draw(in: NSRect(x: hudRect.minX + 12, y: hudRect.minY + (graphStudioStyle ? 6 : 11),
                             width: max(0, hudRect.width - (graphStudioStyle ? 80 : 310)), height: 18))

        let legend = graphStudioStyle ? "\(Int((zoom * 100).rounded()))%" : "Cyan=Callers  •  Green=Callees  •  \(Int((zoom * 100).rounded()))%"
        let style = NSMutableParagraphStyle()
        style.alignment = .right
        let legAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold),
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: style,
        ]
        NSAttributedString(string: legend, attributes: legAttrs)
            .draw(in: NSRect(x: hudRect.maxX - (graphStudioStyle ? 70 : 296),
                             y: hudRect.minY + (graphStudioStyle ? 6 : 11),
                             width: graphStudioStyle ? 58 : 284, height: 18))
    }
}

// MARK: - Xcode Memory Graph Style Left Navigator Models

private final class NavModuleItem: NSObject {
    let name: String
    let color: NSColor
    let children: [NavNodeItem]

    init(name: String, color: NSColor, children: [NavNodeItem]) {
        self.name = name
        self.color = color
        self.children = children
    }
}

private final class NavNodeItem: NSObject {
    let nodeID: String
    let title: String
    let degree: Int
    let color: NSColor
    let symbolName: String

    init(nodeID: String, title: String, degree: Int, color: NSColor, symbolName: String) {
        self.nodeID = nodeID
        self.title = title
        self.degree = degree
        self.color = color
        self.symbolName = symbolName
    }
}

// MARK: - Tab 6 View Controller

@MainActor
final class Tab6CallMapExplorerViewController: NSViewController, NSSearchFieldDelegate, NSOutlineViewDataSource, NSOutlineViewDelegate {
    private let graph: Graph
    let canvas = CallMapCanvasView()
    private let presets = SwiftAttributeGraphCatalog.makePresets()
    private let modeControl = NSSegmentedControl(labels: ["Core (31)", "Full (126)"], trackingMode: .selectOne, target: nil, action: nil)
    private let styleControl = NSSegmentedControl(labels: ["Symbols", "Cards"], trackingMode: .selectOne, target: nil, action: nil)
    private let memoryFocusBtn = NSButton(title: "Memory Focus", target: nil, action: nil)
    private let sidebarToggleBtn = NSButton(title: "Navigator", target: nil, action: nil)
    private let infoPopoverBtn = NSButton(title: "Inspector", target: nil, action: nil)
    private let searchField = NSSearchField()
    private let presetStack = NSStackView()
    private let filterStack = NSStackView()
    private var moduleButtons: [String: NSButton] = [:]
    private let zoomLabel = NSTextField(labelWithString: "72%")

    // Left Xcode-style Navigator sidebar
    private let sidebarScroll = NSScrollView()
    private let outlineView = NSOutlineView()
    private var navModules: [NavModuleItem] = []
    private var sidebarWidthConstraint: NSLayoutConstraint?
    private var isSidebarVisible = true
    private var suppressOutlineSelection = false

    // Top-trailing floating Inspector card (never blocks graph center!)
    private let floatingInspector = FloatingNodeInspectorCard()
    private var isInspectorPinnedHidden = false
    private var didInitialFit = false

    var onTelemetryUpdate: ((Double) -> Void)?

    init(graph: Graph) {
        self.graph = graph
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        view = NSView()
        setupUI()
        rebuildFilterBar()
        rebuildNavigatorData()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        if !didInitialFit && canvas.bounds.width > 100 && canvas.bounds.height > 100 {
            didInitialFit = true
            canvas.fitAll()
        }
    }

    private func setupUI() {
        // Row 1: Navigator toggle + Mode switcher + Memory Focus + Search + Core presets + Zoom/Fit/Reset
        let topBar = NSStackView()
        topBar.orientation = .horizontal
        topBar.spacing = 6
        topBar.alignment = .centerY
        topBar.translatesAutoresizingMaskIntoConstraints = false

        sidebarToggleBtn.setButtonType(.pushOnPushOff)
        sidebarToggleBtn.state = .on
        sidebarToggleBtn.bezelStyle = .rounded
        sidebarToggleBtn.controlSize = .small
        sidebarToggleBtn.target = self
        sidebarToggleBtn.action = #selector(toggleSidebar)
        topBar.addArrangedSubview(sidebarToggleBtn)

        modeControl.selectedSegment = 0
        modeControl.target = self
        modeControl.action = #selector(modeChanged)
        modeControl.controlSize = .small
        topBar.addArrangedSubview(modeControl)

        styleControl.selectedSegment = 0
        styleControl.target = self
        styleControl.action = #selector(styleChanged)
        styleControl.controlSize = .small
        topBar.addArrangedSubview(styleControl)

        memoryFocusBtn.setButtonType(.pushOnPushOff)
        memoryFocusBtn.state = .off
        memoryFocusBtn.bezelStyle = .rounded
        memoryFocusBtn.controlSize = .small
        memoryFocusBtn.target = self
        memoryFocusBtn.action = #selector(memoryFocusToggled)
        memoryFocusBtn.toolTip = "Xcode Memory Graph mode: Callers (Left) -> Selected (Center) -> Callees (Right)"
        topBar.addArrangedSubview(memoryFocusBtn)

        searchField.placeholderString = "Filter / search..."
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(searchCommitted)
        searchField.controlSize = .small
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.widthAnchor.constraint(equalToConstant: 140).isActive = true
        topBar.addArrangedSubview(searchField)

        presetStack.orientation = .horizontal
        presetStack.spacing = 4
        presetStack.alignment = .centerY
        for (i, preset) in presets.prefix(5).enumerated() {
            let btn = NSButton(title: preset.title, target: self, action: #selector(presetTapped(_:)))
            btn.tag = i
            btn.bezelStyle = .rounded
            btn.controlSize = .small
            btn.font = .systemFont(ofSize: 10.5, weight: .medium)
            presetStack.addArrangedSubview(btn)
        }
        topBar.addArrangedSubview(presetStack)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        topBar.addArrangedSubview(spacer)

        infoPopoverBtn.setButtonType(.pushOnPushOff)
        infoPopoverBtn.state = .on
        infoPopoverBtn.bezelStyle = .rounded
        infoPopoverBtn.controlSize = .small
        infoPopoverBtn.target = self
        infoPopoverBtn.action = #selector(toggleInspectorCard)
        infoPopoverBtn.toolTip = "Show or hide the top-trailing floating Inspector card"
        topBar.addArrangedSubview(infoPopoverBtn)

        let zoomOutBtn = NSButton(title: "−", target: self, action: #selector(zoomOut))
        zoomOutBtn.bezelStyle = .rounded
        zoomOutBtn.controlSize = .small

        zoomLabel.font = .monospacedSystemFont(ofSize: 11, weight: .semibold)
        zoomLabel.alignment = .center
        zoomLabel.widthAnchor.constraint(equalToConstant: 42).isActive = true

        let zoomInBtn = NSButton(title: "+", target: self, action: #selector(zoomIn))
        zoomInBtn.bezelStyle = .rounded
        zoomInBtn.controlSize = .small

        let fitBtn = NSButton(title: "Fit", target: self, action: #selector(fitTapped))
        fitBtn.bezelStyle = .rounded
        fitBtn.controlSize = .small

        let resetBtn = NSButton(title: "Reset", target: self, action: #selector(resetTapped))
        resetBtn.bezelStyle = .rounded
        resetBtn.controlSize = .small

        topBar.addArrangedSubview(zoomOutBtn)
        topBar.addArrangedSubview(zoomLabel)
        topBar.addArrangedSubview(zoomInBtn)
        topBar.addArrangedSubview(fitBtn)
        topBar.addArrangedSubview(resetBtn)

        // Row 2: Module Show/Hide Filter Strip
        filterStack.orientation = .horizontal
        filterStack.spacing = 5
        filterStack.alignment = .centerY
        filterStack.translatesAutoresizingMaskIntoConstraints = false

        let filterScroll = NSScrollView()
        filterScroll.documentView = filterStack
        filterScroll.drawsBackground = false
        filterScroll.hasHorizontalScroller = false
        filterScroll.hasVerticalScroller = false
        filterScroll.translatesAutoresizingMaskIntoConstraints = false

        // Left Xcode Memory Graph Navigator OutlineView
        let navCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("nav"))
        navCol.title = "Framework Navigator"
        navCol.width = 212
        outlineView.addTableColumn(navCol)
        outlineView.outlineTableColumn = navCol
        outlineView.headerView = nil
        outlineView.rowHeight = 20
        outlineView.indentationPerLevel = 12
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.target = self
        outlineView.doubleAction = #selector(outlineDoubleClicked)

        sidebarScroll.documentView = outlineView
        sidebarScroll.hasVerticalScroller = true
        sidebarScroll.borderType = .bezelBorder
        sidebarScroll.translatesAutoresizingMaskIntoConstraints = false

        canvas.translatesAutoresizingMaskIntoConstraints = false
        canvas.onTransformChanged = { [weak self] z in
            self?.zoomLabel.stringValue = "\(Int((z * 100).rounded()))%"
        }
        canvas.onNodeSelected = { [weak self] node in
            self?.syncOutlineSelection(to: node?.id)
            self?.updateFloatingInspector(for: node)
        }
        canvas.onNodeDoubleClicked = { [weak self] node, _ in
            self?.isInspectorPinnedHidden = false
            self?.infoPopoverBtn.state = .on
            self?.updateFloatingInspector(for: node)
        }
        canvas.onBackgroundClicked = { [weak self] in
            if self?.canvas.selectedNodeID == nil {
                self?.floatingInspector.isHidden = true
            }
        }

        floatingInspector.translatesAutoresizingMaskIntoConstraints = false
        floatingInspector.isHidden = true
        floatingInspector.onSelectNode = { [weak self] targetID in
            self?.canvas.focusOnNode(targetID, openPopover: false)
            self?.syncModuleButtonStates()
        }
        floatingInspector.onClose = { [weak self] in
            self?.isInspectorPinnedHidden = true
            self?.infoPopoverBtn.state = .off
            self?.floatingInspector.isHidden = true
        }

        view.addSubview(topBar)
        view.addSubview(filterScroll)
        view.addSubview(sidebarScroll)
        view.addSubview(canvas)
        view.addSubview(floatingInspector)

        let sbWidth = sidebarScroll.widthAnchor.constraint(equalToConstant: 230)
        self.sidebarWidthConstraint = sbWidth

        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),

            filterScroll.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: 6),
            filterScroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            filterScroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            filterScroll.heightAnchor.constraint(equalToConstant: 24),

            filterStack.topAnchor.constraint(equalTo: filterScroll.contentView.topAnchor),
            filterStack.bottomAnchor.constraint(equalTo: filterScroll.contentView.bottomAnchor),
            filterStack.leadingAnchor.constraint(equalTo: filterScroll.contentView.leadingAnchor),

            sidebarScroll.topAnchor.constraint(equalTo: filterScroll.bottomAnchor, constant: 6),
            sidebarScroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            sidebarScroll.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -10),
            sbWidth,

            canvas.topAnchor.constraint(equalTo: filterScroll.bottomAnchor, constant: 6),
            canvas.leadingAnchor.constraint(equalTo: sidebarScroll.trailingAnchor, constant: 8),
            canvas.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            canvas.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -10),

            floatingInspector.topAnchor.constraint(equalTo: canvas.topAnchor, constant: 14),
            floatingInspector.trailingAnchor.constraint(equalTo: canvas.trailingAnchor, constant: -14),
        ])
    }

    private func rebuildNavigatorData(filter query: String = "") {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var byMod: [String: [CallMapNode]] = [:]
        for n in canvas.nodes {
            if !q.isEmpty {
                let hit = n.title.lowercased().contains(q)
                    || n.subtitle.lowercased().contains(q)
                    || n.moduleName.lowercased().contains(q)
                    || n.filePath.lowercased().contains(q)
                if !hit { continue }
            }
            byMod[n.moduleName, default: []].append(n)
        }

        // Precompute degree per node
        var deg: [String: Int] = [:]
        for e in canvas.edges {
            deg[e.from, default: 0] += 1
            deg[e.to, default: 0] += 1
        }

        navModules = canvas.orderedModules.compactMap { mod in
            guard let list = byMod[mod], !list.isEmpty else { return nil }
            let color = list.first?.layer.color ?? .systemBlue
            let items = list.map { NavNodeItem(nodeID: $0.id, title: $0.title, degree: deg[$0.id] ?? 0, color: $0.color, symbolName: $0.sfSymbolName) }
            return NavModuleItem(name: mod, color: color, children: items)
        }
        outlineView.reloadData()
        for mod in navModules {
            if canvas.mode == .coreFlow || !q.isEmpty || mod.name == "Update" || mod.name == "Storage" || mod.name == "Subgraph" {
                outlineView.expandItem(mod)
            }
        }
    }

    private func syncOutlineSelection(to nodeID: String?) {
        guard !suppressOutlineSelection else { return }
        suppressOutlineSelection = true
        defer { suppressOutlineSelection = false }
        guard let nodeID else {
            outlineView.deselectAll(nil)
            return
        }
        for mod in navModules {
            if let child = mod.children.first(where: { $0.nodeID == nodeID }) {
                outlineView.expandItem(mod)
                let row = outlineView.row(forItem: child)
                if row >= 0 {
                    outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                    outlineView.scrollRowToVisible(row)
                }
                return
            }
        }
    }

    private func rebuildFilterBar() {
        for v in filterStack.arrangedSubviews {
            filterStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        moduleButtons.removeAll()

        let lbl = NSTextField(labelWithString: "Modules:")
        lbl.font = .systemFont(ofSize: 10.5, weight: .semibold)
        lbl.textColor = .secondaryLabelColor
        filterStack.addArrangedSubview(lbl)

        let showAllBtn = NSButton(title: "All", target: self, action: #selector(showAllModules))
        showAllBtn.bezelStyle = .rounded
        showAllBtn.controlSize = .mini
        filterStack.addArrangedSubview(showAllBtn)

        if canvas.mode == .fullFramework {
            let focusCoreBtn = NSButton(title: "Engine 5", target: self, action: #selector(showCoreFiveModules))
            focusCoreBtn.bezelStyle = .rounded
            focusCoreBtn.controlSize = .mini
            filterStack.addArrangedSubview(focusCoreBtn)
        }

        let hideAllBtn = NSButton(title: "None", target: self, action: #selector(hideAllModules))
        hideAllBtn.bezelStyle = .rounded
        hideAllBtn.controlSize = .mini
        filterStack.addArrangedSubview(hideAllBtn)

        var counts: [String: Int] = [:]
        for n in canvas.nodes { counts[n.moduleName, default: 0] += 1 }

        for mod in canvas.orderedModules {
            let count = counts[mod] ?? 0
            let btn = NSButton(title: "\(mod) (\(count))", target: self, action: #selector(moduleToggleTapped(_:)))
            btn.identifier = NSUserInterfaceItemIdentifier(mod)
            btn.setButtonType(.pushOnPushOff)
            btn.bezelStyle = .rounded
            btn.controlSize = .mini
            btn.font = .systemFont(ofSize: 10, weight: .medium)
            btn.state = canvas.visibleModules.contains(mod) ? .on : .off
            moduleButtons[mod] = btn
            filterStack.addArrangedSubview(btn)
        }
        syncModuleButtonStates()
    }

    private func syncModuleButtonStates() {
        for (mod, btn) in moduleButtons {
            let isOn = canvas.visibleModules.contains(mod)
            btn.state = isOn ? .on : .off
            btn.alphaValue = isOn ? 1.0 : 0.45
        }
        memoryFocusBtn.state = canvas.memoryFocusMode ? .on : .off
    }

    private func updateFloatingInspector(for node: CallMapNode?) {
        guard let node, !isInspectorPinnedHidden else {
            floatingInspector.isHidden = true
            return
        }
        floatingInspector.update(
            node: node,
            callers: canvas.directCallers(of: node.id),
            callees: canvas.directCallees(of: node.id)
        )
        floatingInspector.isHidden = false
    }

    private func closePopover() {
        if canvas.selectedNodeID == nil {
            floatingInspector.isHidden = true
        }
    }

    // MARK: - Actions

    @objc private func toggleSidebar() {
        isSidebarVisible.toggle()
        sidebarToggleBtn.state = isSidebarVisible ? .on : .off
        sidebarWidthConstraint?.constant = isSidebarVisible ? 230 : 0
        sidebarScroll.isHidden = !isSidebarVisible
        view.layoutSubtreeIfNeeded()
        canvas.fitAll()
    }

    @objc private func styleChanged() {
        let style: CallMapNodeStyle = (styleControl.selectedSegment == 0) ? .symbols : .cards
        canvas.setNodeStyle(style)
    }

    @objc private func memoryFocusToggled() {
        let enabled = (memoryFocusBtn.state == .on)
        canvas.setMemoryFocusMode(enabled, refit: true)
        syncModuleButtonStates()
    }

    @objc private func toggleInspectorCard() {
        isInspectorPinnedHidden = (infoPopoverBtn.state == .off)
        if isInspectorPinnedHidden {
            floatingInspector.isHidden = true
        } else if let selID = canvas.selectedNodeID, let node = canvas.node(for: selID) {
            updateFloatingInspector(for: node)
        }
    }

    @objc private func modeChanged() {
        closePopover()
        let newMode: CallMapMode = (modeControl.selectedSegment == 1) ? .fullFramework : .coreFlow
        presetStack.isHidden = (newMode == .fullFramework)
        // Auto-enable Xcode Memory Graph Focus when switching to 126-file Full Framework mode so it's immediately clean!
        canvas.setMode(newMode)
        if newMode == .fullFramework {
            canvas.setMemoryFocusMode(true, refit: true)
        } else {
            canvas.setMemoryFocusMode(false, refit: true)
        }
        rebuildFilterBar()
        rebuildNavigatorData(filter: searchField.stringValue)
    }

    @objc private func moduleToggleTapped(_ sender: NSButton) {
        guard let mod = sender.identifier?.rawValue else { return }
        closePopover()
        canvas.toggleModule(mod)
        syncModuleButtonStates()
        updateFilterCaption()
    }

    @objc private func showAllModules() {
        closePopover()
        canvas.setMemoryFocusMode(false, refit: false)
        canvas.setVisibleModules(Set(canvas.orderedModules))
        syncModuleButtonStates()
        updateFilterCaption()
    }

    @objc private func hideAllModules() {
        closePopover()
        canvas.setMemoryFocusMode(false, refit: false)
        canvas.setVisibleModules([])
        syncModuleButtonStates()
        updateFilterCaption()
    }

    @objc private func showCoreFiveModules() {
        closePopover()
        canvas.setMemoryFocusMode(false, refit: false)
        canvas.setVisibleModules(["Attribute", "Update", "Storage", "Subgraph", "Tracing"])
        syncModuleButtonStates()
        updateFilterCaption()
    }

    private func updateFilterCaption() {
        let visNodes = canvas.visibleNodes.count
        let visMods = canvas.visibleModules.count
        let totalMods = canvas.orderedModules.count
        canvas.statusCaption = "Showing \(visNodes)/\(canvas.nodes.count) nodes across \(visMods)/\(totalMods) modules — 1-click selects, double-click opens Popover."
        canvas.needsDisplay = true
    }

    @objc private func presetTapped(_ sender: NSButton) {
        guard sender.tag >= 0, sender.tag < presets.count else { return }
        closePopover()
        canvas.setMemoryFocusMode(false, refit: false)
        canvas.applyPreset(presets[sender.tag])
        syncModuleButtonStates()
        canvas.fitAll()
    }

    @objc private func zoomIn() {
        closePopover()
        canvas.setZoom(canvas.zoom * 1.18)
    }

    @objc private func zoomOut() {
        closePopover()
        canvas.setZoom(canvas.zoom / 1.18)
    }

    @objc private func fitTapped() {
        closePopover()
        canvas.fitAll()
    }

    @objc private func resetTapped() {
        closePopover()
        canvas.setMemoryFocusMode(false, refit: false)
        canvas.resetLayout()
        syncModuleButtonStates()
    }

    func controlTextDidChange(_ obj: Notification) {
        canvas.applySearch(searchField.stringValue)
        rebuildNavigatorData(filter: searchField.stringValue)
    }

    @objc private func searchCommitted() {
        canvas.applySearch(searchField.stringValue)
        if let firstID = canvas.searchMatches.sorted().first {
            canvas.focusOnNode(firstID, targetZoom: 0.95, openPopover: false)
            syncModuleButtonStates()
        }
    }

    @objc private func outlineDoubleClicked() {
        let row = outlineView.clickedRow
        guard row >= 0, let item = outlineView.item(atRow: row) as? NavNodeItem else { return }
        canvas.focusOnNode(item.nodeID, openPopover: true)
        syncModuleButtonStates()
    }

    // MARK: - NSOutlineViewDataSource / Delegate (Xcode Memory Graph Navigator)

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if item == nil { return navModules.count }
        if let mod = item as? NavModuleItem { return mod.children.count }
        return 0
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        item is NavModuleItem
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if item == nil { return navModules[index] }
        return (item as! NavModuleItem).children[index]
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        let cellID = NSUserInterfaceItemIdentifier("navIconCell")
        let cell: NSTableCellView
        let imgView: NSImageView
        let field: NSTextField

        if let reused = outlineView.makeView(withIdentifier: cellID, owner: self) as? NSTableCellView,
           let iv = reused.imageView,
           let tf = reused.textField {
            cell = reused
            imgView = iv
            field = tf
        } else {
            cell = NSTableCellView()
            cell.identifier = cellID
            imgView = NSImageView()
            imgView.translatesAutoresizingMaskIntoConstraints = false
            field = NSTextField(labelWithString: "")
            field.translatesAutoresizingMaskIntoConstraints = false
            field.lineBreakMode = .byTruncatingTail
            cell.addSubview(imgView)
            cell.addSubview(field)
            cell.imageView = imgView
            cell.textField = field
            NSLayoutConstraint.activate([
                imgView.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                imgView.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                imgView.widthAnchor.constraint(equalToConstant: 14),
                imgView.heightAnchor.constraint(equalToConstant: 14),
                field.leadingAnchor.constraint(equalTo: imgView.trailingAnchor, constant: 5),
                field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
                field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }

        if let mod = item as? NavModuleItem {
            field.stringValue = "\(mod.name) (\(mod.children.count))"
            field.font = .systemFont(ofSize: 11, weight: .bold)
            field.textColor = mod.color
            let sym = mod.children.first?.symbolName ?? "folder.fill"
            imgView.image = NSImage(systemSymbolName: sym, accessibilityDescription: mod.name)
            imgView.contentTintColor = mod.color
        } else if let node = item as? NavNodeItem {
            field.stringValue = "\(node.title)  [\(node.degree)]"
            field.font = .monospacedSystemFont(ofSize: 10.5, weight: .regular)
            field.textColor = .labelColor
            imgView.image = NSImage(systemSymbolName: node.symbolName, accessibilityDescription: node.title)
            imgView.contentTintColor = node.color
        }
        return cell
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !suppressOutlineSelection else { return }
        let row = outlineView.selectedRow
        guard row >= 0, let item = outlineView.item(atRow: row) as? NavNodeItem else { return }
        closePopover()
        suppressOutlineSelection = true
        canvas.focusOnNode(item.nodeID, openPopover: false)
        syncModuleButtonStates()
        suppressOutlineSelection = false
    }

    // MARK: - Tour & Headless Verification Helpers

    func prepareOverviewForTour() {
        isInspectorPinnedHidden = true
        floatingInspector.isHidden = true
        modeControl.selectedSegment = 0
        styleControl.selectedSegment = 0
        canvas.setNodeStyle(.symbols)
        presetStack.isHidden = false
        canvas.setMode(.coreFlow)
        canvas.setMemoryFocusMode(false, refit: false)
        rebuildFilterBar()
        rebuildNavigatorData()
        canvas.inlinePreviewPopoverNodeID = nil
        canvas.applyPreset(presets[0])
        canvas.fitAll()
    }

    func prepareFocusedPopoverForTour() {
        isInspectorPinnedHidden = false
        infoPopoverBtn.state = .on
        modeControl.selectedSegment = 0
        styleControl.selectedSegment = 0
        canvas.setNodeStyle(.symbols)
        presetStack.isHidden = false
        canvas.setMode(.coreFlow)
        canvas.setMemoryFocusMode(false, refit: false)
        rebuildFilterBar()
        rebuildNavigatorData()
        canvas.inlinePreviewPopoverNodeID = nil
        canvas.applyPreset(presets[0])
        canvas.focusOnNode("step_frame", targetZoom: 0.90, openPopover: false)
        if let n = canvas.node(for: "step_frame") {
            updateFloatingInspector(for: n)
        }
        canvas.statusCaption = "Selected: stepUpdateFrame — SF Symbols Mode + Top-Trailing Floating Inspector Card"
        canvas.needsDisplay = true
    }

    func prepareFullFrameworkForTour() {
        isInspectorPinnedHidden = false
        infoPopoverBtn.state = .on
        modeControl.selectedSegment = 1
        styleControl.selectedSegment = 0
        canvas.setNodeStyle(.symbols)
        presetStack.isHidden = true
        canvas.setMode(.fullFramework)
        canvas.setMemoryFocusMode(true, refit: false)
        rebuildFilterBar()
        rebuildNavigatorData()
        canvas.inlinePreviewPopoverNodeID = nil
        canvas.focusOnNode("file_Update_Graph_Update", openPopover: false)
        if let n = canvas.node(for: "file_Update_Graph_Update") {
            updateFloatingInspector(for: n)
        }
        syncModuleButtonStates()
        canvas.fitAll()
    }

    static func runSelfTest() -> String {
        let g = Graph()
        let vc = Tab6CallMapExplorerViewController(graph: g)
        let coreNodes = vc.canvas.nodes
        let coreEdges = vc.canvas.edges
        let coreIDs = Set(coreNodes.map(\.id))

        precondition(coreNodes.count >= 25, "Call map should cover all core SwiftAttributeGraph modules")
        for e in coreEdges {
            precondition(coreIDs.contains(e.from), "Edge source \(e.from) missing from nodes")
            precondition(coreIDs.contains(e.to), "Edge target \(e.to) missing from nodes")
        }
        for preset in vc.presets {
            for nid in preset.highlightedNodes {
                precondition(coreIDs.contains(nid), "Preset \(preset.id) references missing node \(nid)")
            }
            vc.canvas.applyPreset(preset)
        }
        vc.canvas.selectNode("step_frame", openPopover: false)
        precondition(vc.canvas.upstreamNodes.contains("attr_get"), "step_frame must have attr_get as upstream caller")
        precondition(vc.canvas.downstreamNodes.contains("value_policy"), "step_frame must reach value_policy downstream")

        // Verify Full Framework mode (126 real Swift files, 14 modules) + Xcode Memory Focus mode
        vc.canvas.setMode(.fullFramework)
        let fullNodes = vc.canvas.nodes
        let fullEdges = vc.canvas.edges
        let fullIDs = Set(fullNodes.map(\.id))
        precondition(fullNodes.count == 126, "Full Framework mode must contain all 126 real Swift files")
        precondition(vc.canvas.orderedModules.count == 14, "Full Framework mode must contain all 14 modules")
        for e in fullEdges {
            precondition(fullIDs.contains(e.from) && fullIDs.contains(e.to), "Full Framework edge endpoints must exist")
        }
        vc.canvas.setMemoryFocusMode(true, refit: false)
        vc.canvas.focusOnNode("file_Update_Graph_Update", openPopover: false)
        precondition(vc.canvas.visibleNodes.count >= 4 && vc.canvas.visibleNodes.count <= 20, "Memory Focus mode should isolate direct callers + selected + callees")

        vc.canvas.setMemoryFocusMode(false, refit: false)
        vc.canvas.setVisibleModules(["Update", "Storage"], refit: false)
        precondition(vc.canvas.visibleNodes.count == 14, "Filtering to Update (11) + Storage (3) must leave 14 visible files")
        vc.canvas.focusOnNode("file_Tracing_Trace", openPopover: false)
        precondition(vc.canvas.visibleModules.contains("Tracing"), "Focusing a hidden file must automatically unhide its module")

        // Verify world <-> view transform round-trip under zoom & pan
        vc.canvas.setZoom(1.35, around: NSPoint(x: 400, y: 300))
        let testPt = NSPoint(x: 580, y: 210)
        let roundTrip = vc.canvas.viewToWorld(vc.canvas.worldToView(testPt))
        precondition(hypot(roundTrip.x - testPt.x, roundTrip.y - testPt.y) < 0.01, "Zoom/pan transform round-trip failed")

        return """
        1. Core Flow Mode: \(coreNodes.count) functions, \(coreEdges.count) edges, \(vc.presets.count) presets OK
        2. Full Framework Mode: \(fullNodes.count) real files, \(vc.canvas.orderedModules.count) modules, \(fullEdges.count) real code edges OK
        3. Xcode Memory Graph Focus + Module Filter + Double-Click Popover + Zoom/Pan: OK
        """
    }
}
