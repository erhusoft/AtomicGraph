import AppKit
import AtomicGraph

private final class TopAlignedDocumentView: NSView {
    override var isFlipped: Bool { true }
}

/// The details, with the panel's cards behind them: one for each run of rows that starts with a section title.
private final class InspectorCardStack: NSStackView {
    static let padding: CGFloat = 12
    private var cards: [NSView] = []

    override func layout() {
        super.layout()
        var groups: [NSRect] = []
        for view in rows() {
            let frame = view.convert(view.bounds, to: self)
            if groups.isEmpty || view.identifier == StudioTheme.sectionIdentifier {
                groups.append(frame)
            } else {
                groups[groups.count - 1] = groups[groups.count - 1].union(frame)
            }
        }
        while cards.count < groups.count {
            let card = NSView()
            StudioTheme.styleCard(card)
            addSubview(card, positioned: .below, relativeTo: nil)
            cards.append(card)
        }
        for (index, card) in cards.enumerated() {
            card.isHidden = index >= groups.count
            guard index < groups.count else { continue }
            let group = groups[index]
            let frame = NSRect(x: -Self.padding, y: group.minY - Self.padding, width: bounds.width + Self.padding * 2,
                               height: group.height + Self.padding * 2)
            if card.frame != frame { card.frame = frame }
        }
    }

    /// The rows that show, with those of the tab chosen in the Flow details in place of its stack.
    private func rows() -> [NSView] {
        arrangedSubviews.filter { !$0.isHidden }.flatMap { view -> [NSView] in
            guard let tab = view as? NSStackView, tab.identifier?.rawValue.hasPrefix("flow.tab.") == true else { return [view] }
            tab.layoutSubtreeIfNeeded()
            return tab.arrangedSubviews.filter { !$0.isHidden }
        }
    }
}

private final class SidebarActionCell: NSButtonCell {
    override func imageRect(forBounds rect: NSRect) -> NSRect {
        super.imageRect(forBounds: rect.insetBy(dx: 8, dy: 0))
    }

    override func titleRect(forBounds rect: NSRect) -> NSRect {
        super.titleRect(forBounds: rect.insetBy(dx: 8, dy: 0)).offsetBy(dx: 4, dy: 0)
    }
}

/// The three-pane split view. The side panels are cards floating over the canvas, so its dividers, which still drag,
/// take the canvas's color; one is drawn only while the panel beside it is shown.
final class StudioSplitView: NSSplitView {
    override var dividerColor: NSColor { StudioTheme.canvas }

    override func drawDivider(in rect: NSRect) {
        guard subviews.count == 3 else { return super.drawDivider(in: rect) }
        // The divider between a side panel and the canvas sits right against that panel's inner edge.
        let left = subviews[0]
        let right = subviews[2]
        let isLeftDivider = abs(rect.minX - left.frame.maxX) <= 0.5
        let panel = isLeftDivider ? left : right
        guard !panel.isHidden, panel.frame.width > 0,
              isLeftDivider ? left.frame.minX >= -0.5 : right.frame.maxX <= bounds.maxX + 0.5 else { return }
        dividerColor.setFill()
        rect.fill()
    }
}

private final class SidebarActionButton: NSButton {
    /// The hover pill goes past the row, whose text lines up with the others.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 8) }
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { layer?.backgroundColor = StudioTheme.ink.withAlphaComponent(0.08).themed }
    override func mouseExited(with event: NSEvent) { layer?.backgroundColor = nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        cell = SidebarActionCell(textCell: "")
        isBordered = false
        alignment = .left
        font = .systemFont(ofSize: 13, weight: .medium)
        imagePosition = .imageLeading
        contentTintColor = StudioTheme.textSecondary
        wantsLayer = true
        layer?.cornerRadius = 6
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

private final class SidebarRowView: NSTableRowView {
    var indicatorColor: NSColor?

    override func drawSelection(in dirtyRect: NSRect) {
        StudioTheme.rowSelected.setFill()
        let selection = NSRect(x: bounds.minX + 16, y: bounds.minY + 1,
                               width: max(0, bounds.width - 18), height: max(0, bounds.height - 2))
        NSBezierPath(roundedRect: selection, xRadius: 7, yRadius: 7).fill()
        if let indicatorColor {
            let dot = NSRect(x: bounds.maxX - 20, y: bounds.midY - 5, width: 10, height: 10)
            indicatorColor.withAlphaComponent(0.25).setFill()
            NSBezierPath(ovalIn: dot.insetBy(dx: -3, dy: -3)).fill()
            indicatorColor.setFill()
            NSBezierPath(ovalIn: dot).fill()
        }
    }
}

private final class SidebarBranchView: NSView {
    var isLast = false
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        StudioTheme.ink.withAlphaComponent(0.08).setStroke()
        let path = NSBezierPath()
        path.lineWidth = 1
        path.move(to: NSPoint(x: 5, y: 0))
        path.line(to: NSPoint(x: 5, y: isLast ? bounds.midY : bounds.maxY))
        path.move(to: NSPoint(x: 5, y: bounds.midY))
        path.line(to: NSPoint(x: bounds.maxX, y: bounds.midY))
        path.stroke()
    }
}

private final class SidebarDecorationImageView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class SidebarDecorationLabel: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
final class GraphStudioViewController: NSViewController, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, NSSplitViewDelegate, NSToolbarDelegate {
    struct PathEntry {
        let node: CallMapNode
        let depth: Int
        let via: String
    }

    private enum NavigatorRow {
        case module(String, Int)
        case node(CallMapNode)
        /// In Tree mode: a category of triggers with how many match, then its triggers.
        case triggerCategory(TriggerCategory, Int)
        case trigger(TriggerListing)
    }

    let splitView = StudioSplitView()
    let canvas = CallMapCanvasView(frame: .zero, startsEmpty: true)
    /// Shares the explorer's graph, so the hidden groups have one record that both read.
    private(set) lazy var forceGraph = ForceGraphView(frame: .zero, model: ForceGraphModel(sharingGroupsWith: graphState))
    let memoryGraph = MemoryGraphView(frame: .zero)
    let flowTree = FlowTreeView(frame: .zero)
    /// The Flow view: screens and the events that lead from one to another.
    let userFlow = UserFlowView(frame: .zero)
    /// The left sidebar in Flow mode: screen templates, triggers and actions to add to the flow's design.
    let flowLibrary = FlowLibraryView(frame: .zero)
    /// The sidebar's usual contents: the search, the modules and the Nodes or Triggers outline.
    private var navigatorContent: NSView?
    private(set) var viewMode = StudioViewMode.global
    /// The views, in the middle of the title bar.
    let modeToolbar = ModeToolbarView()
    private var canvasOverlays: [NSView] = []
    private var selectingFromForceGraph = false
    /// A row of the Tree view is selecting its function: the tree keeps its root.
    private var selectingFromTree = false
    /// A planned item of the Flow view is being selected: it is no node of the map, so the map's selection clears
    /// without clearing it.
    private var selectingFromFlow = false
    /// The planned step of the Flow view the details single out, when a step's row was selected: they describe its
    /// event.
    private(set) var inspectedFlowStep: String?
    /// The tab the Flow details show; kept as the selection changes.
    private(set) var flowDetailsTab: FlowDetailsTab = .info
    private(set) var flowFunctionPopover: NSPopover?
    private(set) var flowExpressionPopover: NSPopover?
    /// A selection made elsewhere is rooting the tree: the selection is already made.
    private var focusingFromCanvas = false
    /// The Tree view's row the details describe, keyed by the tree's root, or `nil` when they describe a node.
    private(set) var inspectedRowID: String?
    /// The last row chosen in the Tree view and the map selection it left: a condition or a branch is described while
    /// that selection stays.
    private var treeRowSelection: (rowID: String, nodeID: String?)?
    let graphState = ExplorerGraphState()
    private(set) var filteredNodes: [CallMapNode] = []
    private(set) var inspectedNodeID: String?
    private(set) var inspectorText = ""
    var onMapOpened: ((URL) -> Void)?
    var onGenerationStateChanged: ((Bool) -> Void)?
    var onShowWelcome: (() -> Void)?
    var onDocumentChanged: (() -> Void)?
    private(set) var document: StudioMapDocument? { didSet { updateSourceWatcher() } }
    /// Opens declarations in Xcode; replaced in tests.
    var sourceOpener = SourceOpener()
    /// Asks what to map once a project is analyzed, starting from the last choice; `nil` cancels. The dialog also
    /// turns the compiler step on or off (``CallVerificationPreference``). Replaced in tests.
    lazy var chooseMapSelection: @MainActor (ProjectAnalysis, MapSelection) -> MapSelection? = { [unowned self] analysis, initial in
        MapEditorDialogs.mapSelection(analysis: analysis, initial: initial, preferences: preferences)
    }
    /// Verifies calls with the compiler while analyzing, when ``CallVerificationPreference`` is on. Replaced in tests.
    var callIndexProvider: CallIndexProvider = IndexStoreCallIndexProvider()
    /// The compiler step of the analysis running now, which the user can skip.
    private var compilerStep: CompilerStepControl?
    private var selectionStore: MapSelectionStore { MapSelectionStore(preferences: preferences) }
    /// The first node of a path being looked for, and the path to the node selected after it.
    private(set) var pathStartID: String?
    private(set) var currentPath: GraphPathFinder.Path?
    private var scanCache = SwiftScanCache()
    private var sourceWatcher: SourceWatcher?
    private var isRefreshing = false
    private var refreshPending = false
    private(set) var isGenerating = false
    private(set) var navigationHistory: [String] = []

    private let searchField = NSSearchField()
    private let searchShortcutLabel = SidebarDecorationLabel(labelWithString: "⌘F")
    private let graphScopeControl = NSSegmentedControl(labels: ["Global", "Local"], trackingMode: .selectOne, target: nil, action: nil)
    private let depthLabel = NSTextField(labelWithString: "Depth 2")
    private let depthStepper = NSStepper()
    private var graphTabs: [StudioTitlebarButton] = []
    private let moduleTags = TagFlowView()
    private let moduleTagScroll = StudioScrollView()
    private var moduleTagScrollHeight: NSLayoutConstraint?
    private let nodeTable = NSTableView()
    private let nodeScroll = StudioScrollView()
    /// Takes the sidebar's spare height while the Nodes section is collapsed, so the sections stay at the top.
    private let sidebarFiller = NSView()
    private let moduleContents = NSStackView()
    /// Modules open in the Nodes tree; every module starts collapsed.
    private var expandedModules = Set<String>()
    /// The query the tree's open modules were last set for: a new search opens the modules with matches.
    private var navigatorQuery = ""
    /// The selection whose module was last opened, so a module closed by hand stays closed for that selection.
    private var expandedForSelection: String?
    /// Trigger categories closed in the sidebar of the Tree view; every category starts open.
    private var collapsedTriggerCategories = Set<TriggerCategory>()
    /// The header of the sidebar's outline: "Nodes", or "Triggers" in Tree mode.
    private var outlineHeader: NSButton?
    private let inspectorPanelStack = InspectorCardStack()
    /// Where the inspector builders write: the details panel, or the floating card while it is being filled.
    private var inspectorTarget: NSStackView?
    private var inspectorStack: NSStackView { inspectorTarget ?? inspectorPanelStack }
    private let zoomButton = StudioTitlebarButton(frame: .zero)
    /// The zoom the toolbar shows, such as `100%`.
    var zoomTitle: String { zoomButton.title }
    private let engineLabel = NSTextField(wrappingLabelWithString: "")
    private let titleLabel = NSTextField(labelWithString: "Untitled Map")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private var selectToolButton: StudioTitlebarButton?
    private var panToolButton: StudioTitlebarButton?
    private var editingToolbarButtons: [NSButton] = []
    private var mapToolbarButtons: [NSButton] = []
    private var navigatorRows: [NavigatorRow] = []
    private var synchronizingSelection = false
    private var replacingCanvasGraph = false
    private var didInitialFit = false
    private let sourceDocumentation = SourceDocumentation()
    private(set) var projectDisplay: ProjectGraphDisplay?
    private var showsFileGraph = false
    private var splitTopConstraint: NSLayoutConstraint?
    private let titlebarControlsIdentifier = NSToolbarItem.Identifier("GraphViewStudioControls")
    private let leadingControlsIdentifier = NSToolbarItem.Identifier("GraphViewStudioLeadingControls")
    private let modeSwitcherIdentifier = NSToolbarItem.Identifier("GraphViewStudioViews")
    /// The title bar's leading buttons: navigation and opening a map.
    private(set) lazy var leadingControls: NSView = makeLeadingControls()
    /// The title bar's middle: ``modeToolbar``.
    private(set) lazy var modeSwitcher: NSView = makeModeSwitcher()
    private var modeSwitcherWidth: NSLayoutConstraint?
    /// The tools floating over the bottom of the graph.
    private(set) lazy var bottomBar: StudioBottomBar = makeBottomBar()
    private var bottomBarCenter: NSLayoutConstraint?
    /// What ``bottomBar`` was last fitted for.
    private var bottomBarWidth: CGFloat = 0
    private var bottomBarTools: StudioBottomBar.Tools?
    private(set) lazy var titlebarControls: NSView = makeTitlebarControls()
    private(set) lazy var titleAccessory: NSTitlebarAccessoryViewController = makeTitleAccessory()

    // MARK: Workspace state

    static let navigationVisibleKey = "GraphViewStudio.navigationVisible"
    static let detailsVisibleKey = "GraphViewStudio.detailsVisible"
    private static let panelAnimationDuration: CFTimeInterval = 0.22
    /// Where the side panel choices are remembered; set before the view loads.
    var preferences = UserDefaults.standard
    let commandPalette = CommandPaletteView(frame: .zero)
    private let inspectorColorWell = HexColorWell()
    let detailCard = NodeDetailCard(frame: NSRect(x: 0, y: 0, width: NodeDetailCard.width, height: 200))
    let ruleHUD = RuleHUDView(frame: .zero)
    let graphOptionsButton = StudioTitlebarButton(frame: .zero)
    private(set) lazy var graphOptions: GraphOptionsViewController = {
        let options = GraphOptionsViewController(graph: forceGraph)
        options.nodeTypes = { [weak self] in
            guard let self else { return [] }
            return nodeTypeCounts.map { ($0.type, $0.count, hiddenNodeTypes.contains($0.type.id)) }
        }
        // A row is on while its type is shown, so a click on it asks to hide what it shows.
        options.onNodeTypeToggled = { [weak self] id, hidden in self?.setNodeType(id, hidden: hidden) }
        options.linkTypes = { [weak self] in
            guard let self else { return [] }
            return linkTypeCounts.map { ($0.type, $0.count, hiddenLinkTypes.contains($0.type.id)) }
        }
        options.onLinkTypeToggled = { [weak self] id, hidden in self?.setLinkType(id, hidden: hidden) }
        return options
    }()
    private lazy var graphOptionsPopover: NSPopover = {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = graphOptions
        return popover
    }()
    /// Navigation (0) and details (1): whether each should be shown, and how far its slide-in has progressed.
    private var panelTargets: [Bool] = [false, false] {
        didSet { updateNavigationTab() }
    }
    private var panelProgress: [CGFloat] = [0, 0]
    private var panelFrom: [CGFloat] = [0, 0]
    private var panelWidths: [CGFloat] = [292, 304]
    private var panelAnimationStart: CFTimeInterval = 0
    private var panelTimer: Timer?
    private var detailCardDismissedID: String?
    private var canvasScopeIsStale = false
    private var escapeMonitor: Any?

    /// Rule re-evaluations since the last reset, from the explorer state and the force graph model.
    var ruleEvaluations: [String: Int] {
        graphState.ruleCounter.counts.merging(forceGraph.model.ruleCounter.counts) { $0 + $1 }
    }

    private weak var navigationTab: StudioTitlebarButton?
    var isNavigationVisible: Bool { panelTargets[0] }
    var isDetailsVisible: Bool { panelTargets[1] }
    var isCommandPaletteVisible: Bool { !commandPalette.isHidden }
    var isDetailCardVisible: Bool { !detailCard.isHidden }
    var isRuleHUDVisible: Bool { !ruleHUD.isHidden }

    override func loadView() {
        view = NSView()
        StudioTheme.follow(view)
        canvas.graphStudioStyle = true
        splitView.isVertical = true
        splitView.dividerStyle = .thin
        splitView.delegate = self
        splitView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(splitView)
        let topConstraint = splitView.topAnchor.constraint(equalTo: view.topAnchor)
        splitTopConstraint = topConstraint
        NSLayoutConstraint.activate([
            splitView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            splitView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topConstraint,
            splitView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        let sidebar = makeSidebar()
        let graphPanel = makeGraphPanel()
        let inspector = makeInspector()
        sidebar.frame = NSRect(x: 0, y: 0, width: 284, height: 600)
        graphPanel.frame = NSRect(x: 0, y: 0, width: 878, height: 600)
        inspector.frame = NSRect(x: 0, y: 0, width: 290, height: 600)
        splitView.addSubview(sidebar)
        splitView.addSubview(graphPanel)
        splitView.addSubview(inspector)
        splitView.clipsToBounds = true
        installWorkspaceOverlays()

        canvas.onNodeSelected = { [weak self] node in
            guard let self, !self.replacingCanvasGraph else { return }
            let keepLocal = self.selectingFromForceGraph ? self.graphState.isLocal : nil
            self.graphState.select(node?.id)
            if let keepLocal { self.graphState.setLocal(keepLocal) }
            self.updateGraphScope()
            if self.viewMode == .memory, let id = node?.id { self.memoryGraph.focus(id) }
            if self.viewMode == .flow, !self.selectingFromFlow { self.userFlow.select(node?.id) }
            if self.viewMode == .tree, !self.selectingFromTree, let id = node?.id {
                self.focusingFromCanvas = true
                self.flowTree.focus(id)
                self.focusingFromCanvas = false
            }
            if let id = node?.id, self.navigationHistory.last != id {
                self.navigationHistory.append(id)
                if self.navigationHistory.count > 200 { self.navigationHistory.removeFirst() }
            }
            self.showInspector()
        }
        canvas.onTransformChanged = { [weak self] zoom in
            guard let self, !self.canvas.isHidden else { return }
            self.zoomButton.title = "\(Int((zoom * 100).rounded()))%"
        }
        canvas.onNodePositionChanged = { [weak self] id, position in
            guard let self, let document = self.document else { return }
            do {
                try document.moveNode(id, to: position)
                self.projectDisplay = ProjectGraphDisplay(map: document.map)
                self.updateTitlebar()
                self.onDocumentChanged?()
            } catch {
                self.showMapError(error)
            }
        }
        canvas.statusCaption = "Select a node for details  •  Drag canvas or nodes  •  Pinch / ⌘+Scroll zoom"
        forceGraph.onNodeSelected = { [weak self] id in self?.selectFromForceGraph(id) }
        forceGraph.onNodeCommandClicked = { [weak self] id in _ = self?.openInXcode(id) }
        canvas.onNodeCommandClicked = { [weak self] id in _ = self?.openInXcode(id) }
        canvas.onConnectPorts = { [weak self] source, target in self?.connectPorts(source, target) }
        canvas.onAddPort = { [weak self] id in self?.addPort(to: id) }
        forceGraph.onNodeDoubleClicked = { [weak self] id in
            self?.selectFromForceGraph(id)
            self?.setViewMode(.local)
        }
        memoryGraph.onNodeSelected = { [weak self] id in
            self?.selectFromForceGraph(id)
            self?.memoryGraph.focus(id)
        }
        // A row selects its function, if it stands for one, and the details describe the row.
        flowTree.onRowSelected = { [weak self] row in self?.treeRowSelected(row) }
        // A new root is selected, whichever control chose it, and the sidebar marks it among the triggers.
        flowTree.onRootChanged = { [weak self] in
            guard let self else { return }
            if self.viewMode == .tree, !self.focusingFromCanvas {
                self.flowTree.treeView.selectRow("root")
            } else {
                self.syncSelection()
            }
        }
        flowTree.onZoomChanged = { [weak self] in self?.updateZoomTitle() }
        userFlow.onZoomChanged = { [weak self] in self?.updateZoomTitle() }
        userFlow.preferences = { [weak self] in self?.preferences }
        userFlow.onNodeSelected = { [weak self] id in self?.showFlowDetails(id) }
        userFlow.onDesignChanged = { [weak self] in self?.showInspector() }
        userFlow.onSelectionChanged = { [weak self] _ in self?.updateLibraryTarget() }
        flowLibrary.onItemChosen = { [weak self] item in self?.addFromLibrary(item) }
        userFlow.onPrefabsChanged = { [weak self] prefabs in self?.flowLibrary.prefabs = prefabs }
        flowLibrary.onPrefabRenamed = { [weak self] id in self?.userFlow.promptToRenamePrefab(id) }
        flowLibrary.onPrefabDeleted = { [weak self] id in self?.userFlow.promptToDeletePrefab(id) }
        // An event opens in Tree, rooted at it: what it runs, with its conditions.
        userFlow.onEventOpened = { [weak self] id in
            guard let self else { return }
            self.selectFromForceGraph(id)
            self.setViewMode(.tree)
            self.flowTree.focus(id)
        }
        userFlow.colorForModule = { [weak self] module in self?.forceGraph.color(forModule: module) ?? StudioTheme.neutralNode }
        flowTree.colorForModule = { [weak self] module in self?.forceGraph.color(forModule: module) ?? StudioTheme.neutralNode }
        memoryGraph.colorForNode = { [weak self] node in
            self?.forceGraph.color(forModule: node.moduleName, override: node.colorOverride) ?? node.color
        }
        forceGraph.onDepthChanged = { [weak self] depth in self?.setLocalDepth(depth) }
        forceGraph.onViewportChanged = { [weak self] in self?.placeDetailCard() }
        memoryGraph.onViewportChanged = { [weak self] in self?.placeDetailCard() }
        forceGraph.onGroupsChanged = { [weak self] in self?.hiddenGroupsChangedInGraph() }
        forceGraph.onZoomChanged = { [weak self] zoom in
            guard let self, !self.forceGraph.isHidden else { return }
            self.zoomButton.title = "\(Int((zoom * 100).rounded()))%"
            self.placeDetailCard()
        }
        forceGraph.externalStats = { [weak self] in
            guard let graph = self?.graphState.graph else { return "" }
            return "Explorer AG \(graph.counter(for: .nodes)) attrs · \(graph.counter(for: .updates)) updates"
        }
        replaceGraphState()
        rebuildModules()
        search("")
        showInspector()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        if !didInitialFit && splitView.bounds.width > 600 && canvas.bounds.height > 100 {
            didInitialFit = true
            layoutSplit()
            view.layoutSubtreeIfNeeded()
            canvas.fitAll()
        }
        updateModeSwitcherWidth()
        placeBottomBar()
        placeDetailCard()
    }

    private func makeSidebar() -> NSView {
        let panel = studioPanel(StudioTheme.canvas)
        let stack = verticalStack()
        stack.spacing = 4
        let sidebarScroll = scrollView(for: stack, topAligned: true)
        sidebarScroll.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(sidebarScroll)
        NSLayoutConstraint.activate([
            sidebarScroll.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 8),
            sidebarScroll.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -2),
            sidebarScroll.topAnchor.constraint(equalTo: panel.topAnchor, constant: 2),
            sidebarScroll.bottomAnchor.constraint(equalTo: panel.bottomAnchor, constant: -8),
        ])
        sidebarScroll.documentView?.heightAnchor.constraint(greaterThanOrEqualTo: sidebarScroll.contentView.heightAnchor).isActive = true
        navigatorContent = sidebarScroll
        // In Flow mode the library takes the sidebar's place.
        flowLibrary.translatesAutoresizingMaskIntoConstraints = false
        flowLibrary.isHidden = true
        panel.addSubview(flowLibrary)
        NSLayoutConstraint.activate([
            flowLibrary.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 8),
            flowLibrary.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -2),
            flowLibrary.topAnchor.constraint(equalTo: panel.topAnchor, constant: 2),
            flowLibrary.bottomAnchor.constraint(equalTo: panel.bottomAnchor, constant: -8),
        ])

        func section(spacing: CGFloat = 8, verticalPadding: CGFloat = 16) -> NSStackView {
            let section = verticalStack()
            section.spacing = spacing
            section.setContentHuggingPriority(.defaultHigh, for: .vertical)
            section.edgeInsets = NSEdgeInsets(top: verticalPadding, left: 16, bottom: verticalPadding, right: 16)
            StudioTheme.styleCard(section)
            stack.addArrangedSubview(section)
            section.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            return section
        }
        func fill(_ child: NSView, in section: NSStackView) {
            section.addArrangedSubview(child)
            child.widthAnchor.constraint(equalTo: section.widthAnchor, constant: -32).isActive = true
        }
        let header = section(spacing: 3)
        let explorer = heading("Explorer")
        explorer.font = StudioTheme.font(12, .semibold)
        explorer.textColor = StudioTheme.textPrimary
        header.addArrangedSubview(explorer)
        engineLabel.font = StudioTheme.mono(11)
        engineLabel.textColor = StudioTheme.textTertiary
        engineLabel.toolTip = "Live counters from the AtomicGraph graph driving this explorer."
        fill(engineLabel, in: header)
        header.setCustomSpacing(16, after: engineLabel)
        searchField.placeholderString = "Search nodes…"
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(commitSearch)
        searchField.font = .systemFont(ofSize: 14)
        searchField.controlSize = .large
        searchField.isBezeled = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        let searchContainer = NSView()
        StudioTheme.styleControl(searchContainer, radius: 8)
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchShortcutLabel.translatesAutoresizingMaskIntoConstraints = false
        searchShortcutLabel.font = .systemFont(ofSize: 11)
        searchShortcutLabel.textColor = StudioTheme.textSecondary
        searchShortcutLabel.alignment = .center
        searchShortcutLabel.wantsLayer = true
        searchShortcutLabel.layer?.backgroundColor = StudioTheme.ink.withAlphaComponent(0.08).themed
        searchShortcutLabel.layer?.cornerRadius = 4
        searchContainer.addSubview(searchField)
        searchContainer.addSubview(searchShortcutLabel)
        NSLayoutConstraint.activate([
            searchField.leadingAnchor.constraint(equalTo: searchContainer.leadingAnchor, constant: 8),
            searchField.trailingAnchor.constraint(equalTo: searchContainer.trailingAnchor, constant: -8),
            searchField.centerYAnchor.constraint(equalTo: searchContainer.centerYAnchor),
            searchContainer.heightAnchor.constraint(equalToConstant: 32),
            searchShortcutLabel.trailingAnchor.constraint(equalTo: searchContainer.trailingAnchor, constant: -10),
            searchShortcutLabel.centerYAnchor.constraint(equalTo: searchContainer.centerYAnchor),
            searchShortcutLabel.widthAnchor.constraint(equalToConstant: 30),
            searchShortcutLabel.heightAnchor.constraint(equalToConstant: 20),
        ])
        fill(searchContainer, in: header)

        let modules = section()
        let modulesHeader = sidebarSectionButton("Modules", identifier: "modulesSection", action: #selector(toggleModulesSection(_:)))
        fill(modulesHeader, in: modules)
        moduleContents.orientation = .vertical
        moduleContents.alignment = .leading
        moduleContents.spacing = 8
        fill(moduleContents, in: modules)
        let showRow = NSStackView()
        showRow.orientation = .horizontal
        showRow.alignment = .centerY
        showRow.spacing = 10
        for (title, identifier, action) in [("Show All", "modulesAll", #selector(showAllModules(_:))),
                                            ("Hide All", "modulesNone", #selector(showNoModules(_:)))] {
            let control = NSButton(title: title, target: self, action: action)
            control.identifier = NSUserInterfaceItemIdentifier(identifier)
            control.isBordered = false
            control.attributedTitle = NSAttributedString(string: title, attributes: [
                .font: StudioTheme.font(11, .medium), .foregroundColor: StudioTheme.textSecondary,
            ])
            control.toolTip = identifier == "modulesAll" ? "Show every module" : "Hide every module"
            showRow.addArrangedSubview(control)
            // The borderless, styled title is wider than the size measured while the button was made.
            control.invalidateIntrinsicContentSize()
        }
        moduleContents.addArrangedSubview(showRow)
        for control in showRow.arrangedSubviews {
            control.widthAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true
        }
        // Tags wrap to the panel width; past a few lines they scroll.
        let tagDocument = TopAlignedDocumentView()
        tagDocument.translatesAutoresizingMaskIntoConstraints = false
        moduleTags.translatesAutoresizingMaskIntoConstraints = false
        tagDocument.addSubview(moduleTags)
        moduleTagScroll.documentView = tagDocument
        moduleTagScroll.drawsBackground = false
        moduleTagScroll.scrollerStyle = .overlay
        moduleTagScroll.autohidesScrollers = true
        NSLayoutConstraint.activate([
            tagDocument.widthAnchor.constraint(equalTo: moduleTagScroll.contentView.widthAnchor),
            moduleTags.leadingAnchor.constraint(equalTo: tagDocument.leadingAnchor),
            moduleTags.trailingAnchor.constraint(equalTo: tagDocument.trailingAnchor, constant: -10),
            moduleTags.topAnchor.constraint(equalTo: tagDocument.topAnchor),
            moduleTags.bottomAnchor.constraint(equalTo: tagDocument.bottomAnchor),
        ])
        let tagHeight = moduleTagScroll.heightAnchor.constraint(equalToConstant: 0)
        tagHeight.isActive = true
        moduleTagScrollHeight = tagHeight
        moduleTags.onHeightChange = { [weak self] height in
            self?.moduleTagScrollHeight?.constant = min(height, 168)
        }
        moduleContents.addArrangedSubview(moduleTagScroll)
        moduleTagScroll.widthAnchor.constraint(equalTo: moduleContents.widthAnchor).isActive = true

        let nodes = section()
        nodes.setContentHuggingPriority(.defaultLow, for: .vertical)
        let nodesHeader = sidebarSectionButton("Nodes", identifier: "nodesSection", action: #selector(toggleNodesSection(_:)))
        outlineHeader = nodesHeader
        fill(nodesHeader, in: nodes)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("node"))
        nodeTable.addTableColumn(column)
        nodeTable.headerView = nil
        nodeTable.rowHeight = 40
        nodeTable.backgroundColor = .clear
        nodeTable.selectionHighlightStyle = .regular
        nodeTable.dataSource = self
        nodeTable.delegate = self
        nodeTable.intercellSpacing = .zero
        nodeScroll.documentView = nodeTable
        nodeScroll.hasVerticalScroller = true
        nodeScroll.drawsBackground = false
        nodeScroll.scrollerStyle = .overlay
        nodeScroll.autohidesScrollers = true
        nodeScroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        fill(nodeScroll, in: nodes)
        nodeScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 200).isActive = true
        sidebarFiller.identifier = NSUserInterfaceItemIdentifier("sidebarFiller")
        sidebarFiller.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .vertical)
        sidebarFiller.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .vertical)
        sidebarFiller.isHidden = true
        stack.addArrangedSubview(sidebarFiller)
        return panel
    }

    private func makeGraphPanel() -> NSView {
        let panel = studioPanel(StudioTheme.canvas)
        let toolbar = modeToolbar
        func toolbarButton(_ title: String, action: Selector) -> StudioTitlebarButton {
            let control = StudioTitlebarButton(frame: .zero)
            control.title = title
            control.imagePosition = .noImage
            control.font = .systemFont(ofSize: 12, weight: .medium)
            control.contentTintColor = StudioTheme.textSecondary
            control.restingBackgroundColor = StudioTheme.tab
            control.selectedBackgroundColor = StudioTheme.tabSelected
            control.selectedBorderColor = StudioTheme.hairline
            control.layer?.cornerRadius = 6
            control.target = self
            control.action = action
            return control
        }
        let offered = StudioViewMode.offered
        for mode in offered {
            let control = toolbarButton(mode.title, action: #selector(selectGraphTab(_:)))
            control.tag = mode.rawValue
            control.toolTip = mode.help
            control.setAccessibilityLabel(mode.title)
            graphTabs.append(control)
            // Groups end after Memory and after the last canvas view, when those are shown.
            toolbar.add(control, symbol: mode.symbol, endsGroup: mode == .flow || mode == offered.last)
        }
        setSelectedGraphTab(graphTabs[0])
        let paths = toolbarButton("Paths", action: #selector(showPaths(_:)))
        paths.toolTip = "Paths through the selection and recently visited nodes"
        toolbar.add(paths, symbol: "point.topleft.down.curvedto.point.bottomright.up")
        canvas.translatesAutoresizingMaskIntoConstraints = false
        canvas.clipsToBounds = true
        let minimap = StudioMinimapView(canvas: canvas)
        minimap.translatesAutoresizingMaskIntoConstraints = false
        canvas.onCanvasRedraw = { [weak minimap, weak self] in
            minimap?.needsDisplay = true
            self?.placeDetailCard()
        }
        let scopeBar = NSStackView()
        scopeBar.orientation = .horizontal
        scopeBar.alignment = .centerY
        scopeBar.spacing = 8
        scopeBar.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)
        scopeBar.wantsLayer = true
        scopeBar.layer?.backgroundColor = StudioTheme.panel.themed
        scopeBar.layer?.borderColor = StudioTheme.ink.withAlphaComponent(0.13).themed
        scopeBar.layer?.borderWidth = 1
        scopeBar.layer?.cornerRadius = 7
        scopeBar.translatesAutoresizingMaskIntoConstraints = false
        graphScopeControl.identifier = NSUserInterfaceItemIdentifier("graphScope")
        graphScopeControl.selectedSegment = 0
        graphScopeControl.target = self
        graphScopeControl.action = #selector(changeGraphScope(_:))
        graphScopeControl.setToolTip("Show all nodes", forSegment: 0)
        graphScopeControl.setToolTip("Show nodes connected to the selection", forSegment: 1)
        graphScopeControl.setEnabled(false, forSegment: 1)
        depthLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        depthLabel.textColor = StudioTheme.textSecondary
        depthStepper.minValue = 1
        depthStepper.maxValue = Double(Int32.max)
        depthStepper.increment = 1
        depthStepper.intValue = 2
        depthStepper.target = self
        depthStepper.action = #selector(changeLocalDepth(_:))
        depthStepper.setAccessibilityLabel("Local graph depth")
        depthStepper.isEnabled = false
        scopeBar.addArrangedSubview(graphScopeControl)
        scopeBar.addArrangedSubview(depthLabel)
        scopeBar.addArrangedSubview(depthStepper)
        panel.addSubview(canvas)
        panel.addSubview(minimap)
        panel.addSubview(scopeBar)
        forceGraph.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(forceGraph)
        memoryGraph.translatesAutoresizingMaskIntoConstraints = false
        memoryGraph.isHidden = true
        panel.addSubview(memoryGraph)
        flowTree.translatesAutoresizingMaskIntoConstraints = false
        flowTree.isHidden = true
        panel.addSubview(flowTree)
        userFlow.translatesAutoresizingMaskIntoConstraints = false
        userFlow.isHidden = true
        panel.addSubview(userFlow)
        canvasOverlays = [canvas, minimap, scopeBar]
        for view in canvasOverlays { view.isHidden = true }
        bottomBar.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(bottomBar)
        let barCenter = bottomBar.centerXAnchor.constraint(equalTo: panel.centerXAnchor)
        bottomBarCenter = barCenter
        NSLayoutConstraint.activate([barCenter,
                                     bottomBar.bottomAnchor.constraint(equalTo: panel.bottomAnchor, constant: -StudioBottomBar.margin)])
        NSLayoutConstraint.activate([
            canvas.topAnchor.constraint(equalTo: panel.topAnchor),
            canvas.leadingAnchor.constraint(equalTo: panel.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
            canvas.bottomAnchor.constraint(equalTo: panel.bottomAnchor),
            forceGraph.topAnchor.constraint(equalTo: panel.topAnchor),
            forceGraph.leadingAnchor.constraint(equalTo: panel.leadingAnchor),
            forceGraph.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
            forceGraph.bottomAnchor.constraint(equalTo: panel.bottomAnchor),
            memoryGraph.topAnchor.constraint(equalTo: panel.topAnchor),
            memoryGraph.leadingAnchor.constraint(equalTo: panel.leadingAnchor),
            memoryGraph.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
            memoryGraph.bottomAnchor.constraint(equalTo: panel.bottomAnchor),
            flowTree.topAnchor.constraint(equalTo: panel.topAnchor),
            flowTree.leadingAnchor.constraint(equalTo: panel.leadingAnchor),
            flowTree.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
            flowTree.bottomAnchor.constraint(equalTo: panel.bottomAnchor),
            userFlow.topAnchor.constraint(equalTo: panel.topAnchor),
            userFlow.leadingAnchor.constraint(equalTo: panel.leadingAnchor),
            userFlow.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
            userFlow.bottomAnchor.constraint(equalTo: panel.bottomAnchor),
            minimap.trailingAnchor.constraint(equalTo: canvas.trailingAnchor, constant: -12),
            minimap.bottomAnchor.constraint(equalTo: canvas.bottomAnchor, constant: -48),
            minimap.widthAnchor.constraint(equalToConstant: 170),
            minimap.heightAnchor.constraint(equalToConstant: 110),
            scopeBar.topAnchor.constraint(equalTo: canvas.topAnchor, constant: 12),
            scopeBar.trailingAnchor.constraint(equalTo: canvas.trailingAnchor, constant: -12),
        ])
        return panel
    }

    func useExpandedTitlebar(in window: NSWindow) {
        loadViewIfNeeded()
        if window.toolbar == nil {
            let toolbar = NSToolbar(identifier: "GraphViewStudioToolbar")
            if #unavailable(macOS 15.0) {
                toolbar.showsBaselineSeparator = false
            }
            toolbar.delegate = self
            toolbar.centeredItemIdentifiers = [modeSwitcherIdentifier]
            window.toolbar = toolbar
        }
        window.toolbarStyle = .unified
        guard let guide = window.contentLayoutGuide as? NSLayoutGuide else {
            window.toolbar = nil
            window.styleMask.remove(.fullSizeContentView)
            window.titlebarAppearsTransparent = false
            NSLog("GraphViewStudio: window content layout guide is unavailable.")
            return
        }
        splitTopConstraint?.isActive = false
        let constraint = splitView.topAnchor.constraint(equalTo: guide.topAnchor)
        constraint.isActive = true
        splitTopConstraint = constraint
        window.makeFirstResponder(forceGraph)
        view.wantsLayer = true
        view.layer?.backgroundColor = StudioTheme.canvas.themed
        updateModeSwitcherWidth()
    }

    func useStandardContentLayout() {
        guard isViewLoaded else { return }
        splitTopConstraint?.isActive = false
        let constraint = splitView.topAnchor.constraint(equalTo: view.topAnchor)
        constraint.isActive = true
        splitTopConstraint = constraint
        view.window?.toolbar = nil
    }

    private func makeTitleAccessory() -> NSTitlebarAccessoryViewController {
        let accessory = NSTitlebarAccessoryViewController()
        accessory.layoutAttribute = .left
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 120, height: 38))
        let titles = verticalStack()
        titles.translatesAutoresizingMaskIntoConstraints = false
        titles.spacing = 0
        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingMiddle
        subtitleLabel.font = .systemFont(ofSize: 10.5)
        subtitleLabel.textColor = StudioTheme.textSecondary
        subtitleLabel.lineBreakMode = .byTruncatingTail
        titles.addArrangedSubview(titleLabel)
        titles.addArrangedSubview(subtitleLabel)
        container.addSubview(titles)
        NSLayoutConstraint.activate([
            titles.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 8),
            titles.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -4),
            titles.centerYAnchor.constraint(equalTo: container.centerYAnchor),
        ])
        titleLabel.widthAnchor.constraint(equalTo: titles.widthAnchor).isActive = true
        subtitleLabel.widthAnchor.constraint(equalTo: titles.widthAnchor).isActive = true
        accessory.view = container
        updateTitlebar()
        return accessory
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [leadingControlsIdentifier, .flexibleSpace, modeSwitcherIdentifier, .flexibleSpace, titlebarControlsIdentifier]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [leadingControlsIdentifier, .flexibleSpace, modeSwitcherIdentifier, .flexibleSpace, titlebarControlsIdentifier]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        switch itemIdentifier {
        case leadingControlsIdentifier:
            item.label = "Map"
            item.view = leadingControls
        case modeSwitcherIdentifier:
            item.label = "Views"
            item.view = modeSwitcher
        case titlebarControlsIdentifier:
            item.label = "Panels"
            item.view = titlebarControls
        default:
            return nil
        }
        // Plain views in the bar: no shared bezel behind them.
        item.isBordered = false
        return item
    }

    private func makeLeadingControls() -> NSView {
        let navigation = StudioTitlebarButton.tab("sidebar.left", "Explorer", label: "Show or hide navigation (⌘0)",
                                                  target: self, action: #selector(toggleNavigation(_:)))
        navigationTab = navigation
        updateNavigationTab()
        return titlebarRow([
            StudioTitlebarButton.tab("folder.fill", "Project", label: "Open map…", target: self, action: #selector(openProjectMap)),
            navigation,
        ], buttonWidth: 58)
    }

    private func makeTitlebarControls() -> NSView {
        mapToolbarButtons = [
            StudioTitlebarButton.icon("square.and.arrow.down", "Save map", target: self, action: #selector(saveFromToolbar)),
            StudioTitlebarButton.icon("arrow.down.to.line", "Export canvas image", target: self, action: #selector(exportImage)),
        ]
        graphOptionsButton.image = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: "Graph options")?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
        graphOptionsButton.widthAnchor.constraint(equalToConstant: 36).isActive = true
        graphOptionsButton.heightAnchor.constraint(equalToConstant: 32).isActive = true
        let details = StudioTitlebarButton.icon("sidebar.right", "Show or hide details (⌥⌘0)", target: self, action: #selector(toggleDetails(_:)))
        let row = titlebarRow(mapToolbarButtons + [userFlow.simulatorButton, graphOptionsButton, details])
        updateTitlebar()
        return row
    }

    /// Marks the Explorer tab while the navigation panel shows.
    private func updateNavigationTab() {
        navigationTab?.isSelected = isNavigationVisible
        navigationTab?.contentTintColor = isNavigationVisible ? StudioTheme.accent : StudioTheme.textSecondary
    }

    /// Buttons side by side, for an item of the title bar.
    private func titlebarRow(_ buttons: [NSButton], buttonWidth: CGFloat = 36) -> NSView {
        let row = NSStackView(views: buttons)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 2
        row.setHuggingPriority(.required, for: .horizontal)
        row.frame = NSRect(x: 0, y: 0, width: CGFloat(buttons.count) * (buttonWidth + 2) - 2, height: 38)
        return row
    }

    private func makeModeSwitcher() -> NSView {
        loadViewIfNeeded()  // which fills the toolbar
        let container = NSView(frame: NSRect(x: 0, y: 0, width: modeToolbar.fullWidth, height: 38))
        modeToolbar.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(modeToolbar)
        let width = container.widthAnchor.constraint(equalToConstant: modeToolbar.fullWidth)
        modeSwitcherWidth = width
        NSLayoutConstraint.activate([
            width,
            container.heightAnchor.constraint(equalToConstant: 38),
            modeToolbar.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            modeToolbar.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            modeToolbar.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            modeToolbar.heightAnchor.constraint(equalToConstant: 30),
        ])
        return container
    }

    /// Gives the views in the title bar what the window leaves between the title and the trailing buttons, so the
    /// window's toolbar never moves them to its overflow menu.
    func updateModeSwitcherWidth() {
        guard let width = modeSwitcherWidth, let window = view.window ?? modeSwitcher.window else { return }
        // Window buttons, title and leading buttons on one side; the trailing buttons on the other.
        let leading: CGFloat = 84 + titleAccessory.view.frame.width + leadingControls.frame.width + 24
        let trailing = titlebarControls.frame.width + 24
        let centered = window.frame.width - 2 * max(leading, trailing)
        // Centered while the titles fit, then in what is left beside the title.
        let available = centered >= modeToolbar.titlesWidth ? centered : window.frame.width - leading - trailing - 32
        let value = min(modeToolbar.fullWidth, max(220, available))
        let fitted = modeToolbar.width(fitting: value)
        if width.constant != fitted { width.constant = fitted }
    }

    private func makeBottomBar() -> StudioBottomBar {
        func icon(_ symbol: String, _ label: String, _ action: Selector) -> StudioTitlebarButton {
            .icon(symbol, label, target: self, action: action)
        }
        func text(_ title: String, _ label: String, _ action: Selector, width: CGFloat) -> StudioTitlebarButton {
            let control = StudioTitlebarButton(frame: .zero)
            control.title = title
            control.imagePosition = .noImage
            control.font = .systemFont(ofSize: 12)
            control.target = self
            control.action = action
            control.toolTip = label
            control.setAccessibilityLabel(label)
            control.widthAnchor.constraint(equalToConstant: width).isActive = true
            control.heightAnchor.constraint(equalToConstant: 32).isActive = true
            return control
        }
        let select = icon("cursorarrow", "Select and move nodes", #selector(selectTool))
        let pan = icon("hand.draw", "Pan the canvas", #selector(panTool))
        selectToolButton = select
        panToolButton = pan
        setPanTool(canvas.panOnly)
        editingToolbarButtons = [
            icon("link", "Add connection", #selector(addConnectionAction)),
            icon("plus", "Add node", #selector(addNodeAction)),
        ]
        zoomButton.target = self
        zoomButton.action = #selector(showZoomMenu(_:))
        zoomButton.title = "\(Int((canvas.zoom * 100).rounded()))%"
        zoomButton.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        zoomButton.image = NSImage(systemSymbolName: "chevron.up", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .medium))
        zoomButton.imagePosition = .imageTrailing
        zoomButton.toolTip = "Choose zoom"
        zoomButton.setAccessibilityLabel("Choose zoom")
        zoomButton.widthAnchor.constraint(equalToConstant: 68).isActive = true
        zoomButton.heightAnchor.constraint(equalToConstant: 32).isActive = true
        let optional = [titlebarSeparator(), text("Fit", "Fit graph", #selector(fit), width: 40),
                        text("Reset", "Reset zoom", #selector(resetZoom), width: 52)]
        let bar = StudioBottomBar(
            search: icon("magnifyingglass", "Command palette (⌘K)", #selector(showCommandPalette(_:))),
            tools: [.map: [select, pan, titlebarSeparator()] + editingToolbarButtons,
                    .flow: userFlow.makeTools(),
                    .tree: flowTree.makeTools()],
            zoom: [text("−", "Zoom out", #selector(zoomOut), width: 32), zoomButton,
                   text("+", "Zoom in", #selector(zoomIn), width: 32)] + optional,
            optionalZoom: optional)
        updateTitlebar()
        return bar
    }

    /// Centers the bar in the part of the graph the docked detail card leaves, dropping what does not fit.
    private func placeBottomBar() {
        guard isViewLoaded, let panel = bottomBar.superview else { return }
        let covered = detailCard.isHidden ? 0 : NodeDetailCard.width + NodeDetailCardPlacement.margin * 2
        let inset = panel.bounds.width - covered > 480 ? covered : 0
        if bottomBarCenter?.constant != -inset / 2 { bottomBarCenter?.constant = -inset / 2 }
        let available = panel.bounds.width - inset - 16
        if available != bottomBarWidth || bottomBar.tools != bottomBarTools {
            bottomBarWidth = available
            bottomBarTools = bottomBar.tools
            bottomBar.fit(width: available)
        }
    }

    private func titlebarSeparator() -> NSView {
        let line = NSView()
        line.wantsLayer = true
        line.layer?.backgroundColor = StudioTheme.ink.withAlphaComponent(0.12).themed
        line.widthAnchor.constraint(equalToConstant: 1).isActive = true
        line.heightAnchor.constraint(equalToConstant: 18).isActive = true
        return line
    }

    func updateTitlebar() {
        let title = document?.url?.deletingPathExtension().lastPathComponent ?? projectDisplay?.map.project ?? "Untitled Map"
        titleLabel.stringValue = title
        if let document {
            subtitleLabel.stringValue = "\(document.map.project) · \(document.isEdited ? "Unsaved" : "Saved")"
        } else {
            subtitleLabel.stringValue = projectDisplay == nil ? "No map open" : "Map preview"
        }
        for control in editingToolbarButtons { control.isEnabled = document != nil && !isGenerating }
        for control in mapToolbarButtons { control.isEnabled = document != nil && !isGenerating }
    }

    private func makeInspector() -> NSView {
        let panel = studioPanel(StudioTheme.canvas)
        inspectorStack.orientation = .vertical
        inspectorStack.alignment = .leading
        inspectorStack.spacing = 8
        let scroll = scrollView(for: inspectorStack, topAligned: true, inset: InspectorCardStack.padding)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 2),
            scroll.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -8),
            scroll.topAnchor.constraint(equalTo: panel.topAnchor, constant: 2),
            scroll.bottomAnchor.constraint(equalTo: panel.bottomAnchor, constant: -8),
        ])
        return panel
    }

    /// A scroll view around `stack`, `inset` from its edges.
    private func scrollView(for stack: NSStackView, topAligned: Bool = false, inset: CGFloat = 0) -> NSScrollView {
        let scroll = StudioScrollView()
        let document = topAligned ? TopAlignedDocumentView() : NSView()
        document.translatesAutoresizingMaskIntoConstraints = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        scroll.documentView = document
        NSLayoutConstraint.activate([
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: inset),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -inset),
            stack.topAnchor.constraint(equalTo: document.topAnchor, constant: inset),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -inset),
        ])
        return scroll
    }

    private func verticalStack() -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.distribution = .fill
        stack.spacing = 8
        return stack
    }

    private func studioPanel(_ color: NSColor = StudioTheme.sidebar) -> NSView {
        let panel = NSView()
        panel.wantsLayer = true
        panel.layer?.backgroundColor = color.themed
        return panel
    }

    private func sidebarHeading(_ title: String) -> NSTextField {
        StudioTheme.sectionLabel(title)
    }

    private func sidebarSectionButton(_ title: String, identifier: String, action: Selector,
                                      symbol: String = "chevron.down", height: CGFloat = 22) -> NSButton {
        let control = StudioTitlebarButton(frame: .zero)
        control.title = title
        control.imagePosition = .noImage
        control.alignment = .left
        control.font = StudioTheme.font(12, .semibold)
        control.contentTintColor = StudioTheme.textPrimary
        control.identifier = NSUserInterfaceItemIdentifier(identifier)
        control.target = self
        control.action = action
        control.heightAnchor.constraint(equalToConstant: height).isActive = true
        let arrow = SidebarDecorationImageView()
        arrow.identifier = NSUserInterfaceItemIdentifier("disclosure")
        arrow.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
        arrow.contentTintColor = StudioTheme.textSecondary
        arrow.translatesAutoresizingMaskIntoConstraints = false
        control.addSubview(arrow)
        NSLayoutConstraint.activate([
            arrow.trailingAnchor.constraint(equalTo: control.trailingAnchor, constant: -4),
            arrow.centerYAnchor.constraint(equalTo: control.centerYAnchor),
            arrow.widthAnchor.constraint(equalToConstant: 12),
            arrow.heightAnchor.constraint(equalToConstant: 12),
        ])
        return control
    }

    private func setDisclosure(_ control: NSButton, expanded: Bool) {
        guard let arrow = control.subviews.first(where: { $0.identifier?.rawValue == "disclosure" }) as? NSImageView else { return }
        arrow.image = NSImage(systemSymbolName: expanded ? "chevron.down" : "chevron.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
    }

    private func heading(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        return label
    }

    private func button(_ title: String, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        button.controlSize = .small
        return button
    }

    private func clear(_ stack: NSStackView) {
        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
    }

    private func rebuildModules() {
        let counts = canvas.nodes.reduce(into: [String: Int]()) { $0[$1.moduleName, default: 0] += 1 }
        let tags = canvas.orderedModules.map { module -> ModuleTagButton in
            let tag = ModuleTagButton(module: module, count: counts[module, default: 0],
                                      color: forceGraph.color(forModule: module),
                                      isOn: canvas.visibleModules.contains(module))
            tag.target = self
            tag.action = #selector(moduleTagClicked(_:))
            return tag
        }
        moduleTags.setTags(tags)
    }

    private func replaceGraphState() {
        graphState.replaceGraph(nodes: canvas.nodes, edges: canvas.edges, modules: canvas.orderedModules, project: projectDisplay)
        forceGraph.setGraph(nodes: canvas.nodes, edges: canvas.edges)
        forceGraph.setStyles(nodeShapes: projectDisplay?.nodeShapes ?? [:], linkStyles: projectDisplay?.linkStyles ?? [:])
        memoryGraph.setGraph(nodes: canvas.nodes, edges: canvas.edges)
        flowTree.setMap(projectDisplay?.map)
        userFlow.setMap(projectDisplay?.map)
        if viewMode == .tree { flowTree.rootAtEntryPoint() }
        canvas.setCardPorts(graphState.cardPorts)
        updateGraphScope()
    }

    private func updateGraphScope() {
        // The local scope is a breadth-first walk; only pull it for a view that shows it. A hidden canvas catches up
        // when it is shown again.
        if viewMode.usesCanvas {
            canvas.setVisibleNodeIDs(graphState.localScope)
            canvasScopeIsStale = false
        } else {
            canvasScopeIsStale = true
        }
        graphScopeControl.selectedSegment = graphState.isLocal ? 1 : 0
        graphScopeControl.setEnabled(canvas.selectedNodeID != nil, forSegment: 1)
        depthLabel.stringValue = "Depth \(graphState.localDepth)"
        depthStepper.doubleValue = Double(graphState.localDepth)
        depthStepper.isEnabled = graphState.isLocal
        forceGraph.setScope(viewMode == .local ? graphState.localScope : nil)
        forceGraph.select(canvas.selectedNodeID)
        forceGraph.setScopeState(local: graphState.isLocal, canBeLocal: canvas.selectedNodeID != nil, depth: graphState.localDepth)
        updateEngineLabel()
    }

    func setGraphScopeLocal(_ enabled: Bool) {
        if !enabled && showsFileGraph {
            let selected = canvas.selectedNodeID
            let modules = graphState.visibleModules
            let allModulesVisible = modules == Set(canvas.orderedModules)
            showProjectGraph(refit: false)
            if !allModulesVisible {
                applyVisibleModules(modules, refit: false)
                rebuildModules()
                reloadNavigator()
            }
            if let selected { focusNode(selected) }
        }
        graphState.setLocal(enabled)
        updateGraphScope()
    }

    func setLocalDepth(_ depth: Int) {
        graphState.setDepth(depth)
        updateGraphScope()
    }

    @objc private func changeGraphScope(_ sender: NSSegmentedControl) {
        setGraphScopeLocal(sender.selectedSegment == 1)
    }

    @objc private func changeLocalDepth(_ sender: NSStepper) {
        setLocalDepth(Int(sender.intValue))
    }

    private func updateEngineLabel() {
        let graph = graphState.graph
        engineLabel.stringValue = "\(graph.counter(for: .nodes)) attributes · \(graph.counter(for: .updates)) updates"
    }

    private func applyVisibleModules(_ modules: Set<String>, refit: Bool = true) {
        graphState.setVisibleModules(modules)
        canvas.setVisibleModules(graphState.visibleModules, refit: refit)
        forceGraph.groupsDidChange()
        updateEngineLabel()
    }

    /// The popover or the groups panel changed the shared hidden groups: bring the canvas and the sidebar along.
    private func hiddenGroupsChangedInGraph() {
        canvas.setVisibleModules(graphState.visibleModules, refit: false)
        rebuildModules()
        reloadNavigator()
        syncSelection()
        updateEngineLabel()
    }

    func setModuleVisible(_ module: String, visible: Bool) {
        var modules = graphState.visibleModules
        if visible { modules.insert(module) } else { modules.remove(module) }
        applyVisibleModules(modules)
        rebuildModules()
        reloadNavigator()
        syncSelection()
    }

    func showModuleGroup(_ name: String) {
        guard let module = canvas.orderedModules.first(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else { return }
        applyVisibleModules([module])
        rebuildModules()
        reloadNavigator()
        syncSelection()
    }

    func paths(outgoing: Bool) -> [PathEntry] {
        guard let selected = canvas.selectedNodeID else { return [] }
        let nodes = Dictionary(uniqueKeysWithValues: canvas.nodes.map { ($0.id, $0) })
        var neighbors: [String: [String]] = [:]
        for edge in canvas.edges {
            neighbors[outgoing ? edge.from : edge.to, default: []].append(outgoing ? edge.to : edge.from)
        }
        var queue: [(id: String, depth: Int)] = [(selected, 0)]
        var seen: Set<String> = [selected]
        var result: [PathEntry] = []
        var cursor = 0
        while cursor < queue.count {
            let current = queue[cursor]
            cursor += 1
            for id in neighbors[current.id, default: []] where seen.insert(id).inserted {
                guard let node = nodes[id] else { continue }
                result.append(PathEntry(node: node, depth: current.depth + 1, via: current.id))
                queue.append((id, current.depth + 1))
            }
        }
        return result
    }

    func setPanTool(_ pan: Bool) {
        canvas.panOnly = pan
        selectToolButton?.isSelected = !pan
        panToolButton?.isSelected = pan
    }

    func zoomMenu() -> NSMenu {
        let menu = NSMenu(title: "Zoom")
        for percent in [25, 50, 75, 100, 125, 150, 200] {
            let item = NSMenuItem(title: "\(percent)%", action: #selector(selectZoom(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = percent
            item.state = Int((canvas.zoom * 100).rounded()) == percent ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    func exportCanvas(to url: URL) throws {
        guard canvas.bounds.width > 0, canvas.bounds.height > 0,
              let bitmap = canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds) else {
            throw ProjectMap.MapError.invalid("The canvas is not ready to export.")
        }
        canvas.cacheDisplay(in: canvas.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw ProjectMap.MapError.invalid("Could not encode the canvas as a PNG image.")
        }
        try data.write(to: url, options: .atomic)
    }

    func search(_ query: String) {
        searchField.stringValue = query
        searchShortcutLabel.isHidden = !query.isEmpty || searchField.currentEditor() != nil
        graphState.setQuery(query)
        let result = graphState.searchResult
        filteredNodes = result.nodes
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed != navigatorQuery {
            navigatorQuery = trimmed
            expandedModules = trimmed.isEmpty ? [] : Set(filteredNodes.map(\.moduleName))
            // A new search shows its matches in every trigger category.
            if !trimmed.isEmpty { collapsedTriggerCategories = [] }
        }
        canvas.setSearchMatches(result.matches)
        forceGraph.setSearchMatches(result.matches)
        reloadNavigator()
        syncSelection()
        updateEngineLabel()
    }

    /// Whether the sidebar lists triggers rather than nodes: in Tree mode.
    private var navigatorShowsTriggers: Bool { viewMode == .tree }

    /// Rebuilds the Nodes tree from the search result, leaving out the modules hidden in the graph. In Tree mode it
    /// lists the triggers instead, by category.
    private func reloadNavigator() {
        if navigatorShowsTriggers {
            let hidden = Set(canvas.orderedModules).subtracting(canvas.visibleModules)
            let sections = TriggerOutline.sections(flowTree.model.triggerListings, query: navigatorQuery, hiddenModules: hidden,
                                                   collapsed: collapsedTriggerCategories)
            navigatorRows = sections.flatMap { section in
                [NavigatorRow.triggerCategory(section.category, section.count)] + section.triggers.map(NavigatorRow.trigger)
            }
            nodeTable.reloadData()
            return
        }
        let visible = canvas.visibleModules
        let byModule = Dictionary(grouping: filteredNodes, by: \.moduleName)
        navigatorRows = canvas.orderedModules.flatMap { module -> [NavigatorRow] in
            guard visible.contains(module), let nodes = byModule[module], !nodes.isEmpty else { return [] }
            return [.module(module, nodes.count)] + (expandedModules.contains(module) ? nodes.map(NavigatorRow.node) : [])
        }
        nodeTable.reloadData()
    }

    /// The titles of the nodes the Nodes tree shows, in order.
    var navigatorNodeTitles: [String] {
        navigatorRows.compactMap { if case let .node(node) = $0 { return node.title } else { return nil } }
    }

    /// Opens or closes a module in the Nodes tree.
    func toggleNavigatorModule(_ module: String) {
        if !expandedModules.insert(module).inserted { expandedModules.remove(module) }
        reloadNavigator()
        syncSelection()
    }

    /// The modules the Nodes tree lists, in order.
    var navigatorModules: [String] {
        navigatorRows.compactMap { if case let .module(name, _) = $0 { return name } else { return nil } }
    }

    /// The trigger categories the sidebar lists in Tree mode, in order.
    var navigatorTriggerSections: [String] {
        navigatorRows.compactMap { if case let .triggerCategory(category, _) = $0 { return category.title } else { return nil } }
    }

    /// The triggers the sidebar shows in Tree mode, as `Owner.name`, in order.
    var navigatorTriggerTitles: [String] {
        navigatorRows.compactMap { if case let .trigger(listing) = $0 { return listing.title } else { return nil } }
    }

    /// The trigger selected in the sidebar: the tree's root, when it is listed.
    var navigatorSelectedTriggerID: String? {
        let row = nodeTable.selectedRow
        guard navigatorRows.indices.contains(row), case let .trigger(listing) = navigatorRows[row] else { return nil }
        return listing.id
    }

    /// Opens or closes a category of triggers in the sidebar.
    func toggleNavigatorTriggerCategory(_ category: TriggerCategory) {
        if !collapsedTriggerCategories.insert(category).inserted { collapsedTriggerCategories.remove(category) }
        reloadNavigator()
        syncSelection()
    }

    /// Roots the tree at a trigger and selects it, as a click on it in the sidebar does.
    private func selectNavigatorTrigger(_ id: String) {
        if flowTree.model.rootID == id {
            flowTree.treeView.selectRow("root")
        } else {
            flowTree.focus(id)
        }
    }

    /// Whether the sidebar shows the Flow view's library: in Flow mode.
    var isFlowLibraryShown: Bool { !flowLibrary.isHidden }
    /// Whether the sidebar shows its search, modules and outline: outside Flow mode.
    var isNavigatorOutlineShown: Bool { navigatorContent?.isHidden == false }

    /// Shows the outline that fits the view mode: triggers in Tree mode, the library in Flow mode, nodes otherwise.
    private func updateNavigatorForViewMode() {
        let library = viewMode == .flow
        flowLibrary.isHidden = !library
        navigatorContent?.isHidden = library
        if library { updateLibraryTarget() }
        let triggers = navigatorShowsTriggers
        outlineHeader?.title = triggers ? "Triggers" : "Nodes"
        searchField.placeholderString = triggers ? "Search triggers…" : "Search nodes…"
        reloadNavigator()
        // The details follow: the selected row in Tree mode, the selected node elsewhere.
        showInspector()
    }

    func focusNode(_ id: String) {
        if let display = projectDisplay, display.nodesByID[id] != nil, canvas.node(for: id) == nil {
            showProjectGraph()
        }
        canvas.focusOnNode(id, targetZoom: 0.95)
        forceGraph.select(canvas.selectedNodeID, center: true)
        graphState.setVisibleModules(canvas.visibleModules)
        _ = graphState.visibleModules
        updateEngineLabel()
        rebuildModules()
        reloadNavigator()
        syncSelection()
    }

    private func syncSelection() {
        synchronizingSelection = true
        defer { synchronizingSelection = false }
        if navigatorShowsTriggers {
            // The sidebar marks the tree's root; a row selected inside the tree leaves it as it is.
            if let root = flowTree.model.rootID, let row = navigatorRows.firstIndex(where: {
                if case let .trigger(listing) = $0 { return listing.id == root }
                return false
            }) {
                nodeTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                nodeTable.scrollRowToVisible(row)
            } else {
                nodeTable.deselectAll(nil)
            }
            return
        }
        if let id = canvas.selectedNodeID, id != expandedForSelection, let node = canvas.node(for: id) {
            expandedForSelection = id
            if expandedModules.insert(node.moduleName).inserted { reloadNavigator() }
        }
        if let id = canvas.selectedNodeID, let row = navigatorRows.firstIndex(where: {
            if case let .node(node) = $0 { return node.id == id }
            return false
        }) {
            nodeTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            nodeTable.scrollRowToVisible(row)
        } else {
            nodeTable.deselectAll(nil)
        }
    }

    /// While positive, ``showInspector()`` only notes that it is due, so an action that selects a node more than once
    /// builds the inspector once.
    private var inspectorDeferrals = 0
    private var inspectorIsDue = false

    private func showInspector() {
        guard inspectorDeferrals == 0 else {
            inspectorIsDue = true
            return
        }
        flowFunctionPopover?.close()
        flowFunctionPopover = nil
        flowExpressionPopover?.close()
        flowExpressionPopover = nil
        let previousStep = inspectedFlowStep
        updatePath()
        buildInspector()
        syncSelection()
        updateEngineLabel()
        updateDetailCard()
        if viewMode == .flow, let step = inspectedFlowStep, step != previousStep,
           userFlow.design.action(step)?.kind == .callFunction {
            let stack = isDetailsVisible ? inspectorStack : detailCard.stack
            stack.enclosingScrollView?.layoutSubtreeIfNeeded()
            if let choose = inspectorControl(Self.flowStepIdentifier(step, "chooseFunction").rawValue, in: stack) {
                choose.scrollToVisible(choose.bounds.insetBy(dx: 0, dy: -32))
            }
        }
    }

    private func buildInspector() {
        if let id = inspectedFlowItem() {
            buildFlowInspector(id)
            return
        }
        if let row = inspectedTreeRow() {
            buildTreeInspector(row)
            return
        }
        inspectedRowID = nil
        let result = graphState.inspector
        let node = result.node
        inspectedNodeID = node?.id
        clear(inspectorStack)
        addInspectorSection("NODE DETAILS")
        guard node != nil else {
            inspectorText = "Select a node to explore its documentation and relationships."
            let empty = NSImageView(image: NSImage(systemSymbolName: "point.3.filled.connected.trianglepath.dotted",
                                                   accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 28, weight: .light)) ?? NSImage())
            empty.contentTintColor = StudioTheme.textTertiary
            inspectorStack.addArrangedSubview(empty)
            inspectorStack.setCustomSpacing(12, after: empty)
            addInspectorText(inspectorText, color: StudioTheme.textTertiary)
            addInspectorSection("CANVAS")
            addAppearanceRow()
            return
        }
        if let projectNode = result.projectNode {
            showProjectInspector(projectNode, result: result)
            addPathSection()
        } else {
            inspectorText = "The selected node is not present in the current map."
            addInspectorText(inspectorText, color: .systemOrange)
        }
    }

    private func showProjectInspector(_ node: ProjectMap.Node, result: ExplorerInspector) {
        inspectorText = "\(node.name)\n\(node.path)\n\(node.documentation ?? "No documentation provided.")"
        let typeID = projectDisplay?.map.nodeType(of: node) ?? ProjectMap.defaultType(for: node.kind)
        let kind = projectDisplay?.nodeTypes[typeID]?.name ?? "Node"
        let makesCalls = ["function", "initializer", "deinit", "subscript"].contains(typeID)
        let module = result.node?.moduleName ?? "Root"
        let color = forceGraph.color(forModule: module, override: result.node?.colorOverride)
        let header = InspectorHeaderView(title: node.name, module: module, kind: kind, color: color,
                                         symbol: result.node?.sfSymbolName ?? "circle.fill", identifier: node.id)
        inspectorStack.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: inspectorStack.widthAnchor).isActive = true
        var stats: [(value: String, caption: String)] = [("\(result.callers.count)", "Incoming"), ("\(result.callees.count)", "Outgoing")]
        if !result.functions.isEmpty || node.kind == .file { stats.append(("\(result.functions.count)", "Contains")) }
        let statsView = InspectorStatsView(stats)
        inspectorStack.addArrangedSubview(statsView)
        statsView.widthAnchor.constraint(equalTo: inspectorStack.widthAnchor).isActive = true
        if let symbolName = node.symbolName {
            if NSImage(systemSymbolName: symbolName, accessibilityDescription: node.name) == nil {
                addInspectorText("SF Symbol “\(symbolName)” is not available on this Mac.", color: .systemOrange)
            }
        }
        if canOpenInXcode(node) {
            addInspectorAction("Open in Xcode", symbol: "hammer", action: #selector(openSelectionInXcode))
        }
        if document != nil {
            addAppearanceControls(node)
            addInspectorSection("ACTIONS")
            addInspectorAction("Edit Node…", symbol: "square.and.pencil", action: #selector(editNodeAction))
            addInspectorAction("Add Connection…", symbol: "link", action: #selector(addConnectionAction))
            addInspectorAction("Edit Connection…", symbol: "pencil", action: #selector(editConnectionAction))
            addInspectorAction("Delete Connection…", symbol: "link.badge.minus", action: #selector(deleteConnectionAction))
            addInspectorAction("Delete Node…", symbol: "trash", action: #selector(deleteNodeAction), destructive: true)
        }
        addInspectorSection("DOCUMENTATION")
        addDocumentationCard(node.documentation ?? "No documentation provided.")
        if !node.path.isEmpty {
            addInspectorSection("SOURCE")
            let location = node.line.map { "\(node.path):\($0)" } ?? node.path
            addInspectorText(location, font: .monospacedSystemFont(ofSize: 11, weight: .regular), color: StudioTheme.textTertiary)
        }
        if node.kind == .file || !result.functions.isEmpty {
            let children = result.functions
            addInspectorSection("CONTAINS · \(children.count)")
            inspectorText += "\nCONTAINS · \(children.count)"
            if children.isEmpty { addInspectorText("No declarations found.", color: StudioTheme.textTertiary) }
            for child in children {
                let type = projectDisplay.flatMap { $0.nodeTypes[$0.map.nodeType(of: child)]?.name } ?? ""
                addInspectorLink(child.name, caption: ([type] + [child.line.map { "L\($0)" }].compactMap { $0 }).joined(separator: " · "),
                                 id: child.id, module: child.module ?? module, action: #selector(projectFunctionSelected(_:)))
            }
        }
        if makesCalls {
            addInspectorSection("SIGNATURE")
            addInspectorText(node.inputs.isEmpty ? "Inputs: none" : "Inputs:\n" + node.inputs.joined(separator: "\n"))
            addInspectorText("Output: \(node.output ?? "Not specified")")
            addInspectorSection("POSSIBLE CALLS")
            addInspectorText("Name-based candidates, not confirmed call targets.", color: StudioTheme.textTertiary)
            addProjectRelations("Possible callers", nodes: result.projectCallers)
            addProjectRelations("Possible callees", nodes: result.projectCallees)
            addInspectorSection("UNRESOLVED CALLS · \(node.unresolvedCalls.count)")
            addInspectorText(node.unresolvedCalls.isEmpty ? "None detected." : node.unresolvedCalls.joined(separator: ", "),
                             color: StudioTheme.textTertiary)
            inspectorText += "\n\(node.inputs.joined(separator: "\n"))\n\(node.output ?? "")\n\(node.unresolvedCalls.joined(separator: ", "))"
        } else {
            addInspectorSection("RELATIONSHIPS")
            addRelations("Incoming", nodes: result.callers)
            addRelations("Outgoing", nodes: result.callees)
        }
    }

    @discardableResult
    private func addInspectorAction(_ title: String, symbol: String, action: Selector, destructive: Bool = false) -> NSButton {
        let control = SidebarActionButton(frame: .zero)
        control.title = title
        control.target = self
        control.action = action
        control.font = StudioTheme.font(12.5, .medium)
        control.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
        if destructive {
            control.contentTintColor = StudioTheme.danger
        }
        inspectorStack.addArrangedSubview(control)
        control.widthAnchor.constraint(equalTo: inspectorStack.widthAnchor).isActive = true
        control.heightAnchor.constraint(equalToConstant: InspectorPropertyRow.height).isActive = true
        inspectorStack.setCustomSpacing(0, after: control)
        return control
    }

    private func addDocumentationCard(_ text: String) {
        let card = NSStackView()
        card.orientation = .vertical
        card.alignment = .leading
        card.spacing = 5
        let header = NSTextField(labelWithString: "Inline documentation")
        header.font = StudioTheme.font(11, .semibold)
        header.textColor = StudioTheme.textSecondary
        let body = NSTextField(wrappingLabelWithString: text)
        body.font = StudioTheme.font(12)
        body.textColor = StudioTheme.textPrimary
        body.isSelectable = true
        card.addArrangedSubview(header)
        card.addArrangedSubview(body)
        inspectorStack.addArrangedSubview(card)
        card.widthAnchor.constraint(equalTo: inspectorStack.widthAnchor).isActive = true
        body.widthAnchor.constraint(equalTo: card.widthAnchor).isActive = true
    }

    private func addAppearanceControls(_ node: ProjectMap.Node) {
        addInspectorSection("APPEARANCE")
        if let map = document?.map {
            let row = NSStackView()
            row.orientation = .horizontal
            row.spacing = 6
            let popup = FlowMenuButton(frame: .zero, pullsDown: false)
            popup.identifier = NSUserInterfaceItemIdentifier("nodeType")
            popup.rowTitle = "Type"
            popup.accent = StudioTheme.accent
            let types = map.resolvedNodeTypes
            for type in types {
                popup.addChoice(type.name, value: type.id, symbol: type.symbol ?? "circle.fill",
                                tint: type.colorHex.flatMap(NodeAppearance.color(from:)) ?? StudioTheme.accent)
            }
            popup.setContentHuggingPriority(.defaultLow, for: .horizontal)
            popup.selectItem(at: types.firstIndex { $0.id == map.nodeType(of: node) } ?? 0)
            popup.target = self
            popup.action = #selector(nodeTypeSelected(_:))
            let edit = FlowPanelButton(title: "Edit Type…", symbol: "slider.horizontal.3", target: self,
                                       action: #selector(editNodeTypeAction))
            edit.identifier = NSUserInterfaceItemIdentifier("editNodeType")
            edit.setContentHuggingPriority(.required, for: .horizontal)
            row.addArrangedSubview(popup)
            row.addArrangedSubview(edit)
            inspectorStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: inspectorStack.widthAnchor).isActive = true
        }
        addInspectorText("Color", font: .systemFont(ofSize: 11, weight: .medium))
        let currentHex = node.colorHex?.uppercased()
        let swatches = NodeAppearance.presetColors.compactMap { name, hex -> AppearanceColorSwatch? in
            guard let color = NodeAppearance.color(from: hex) else { return nil }
            let control = AppearanceColorSwatch(color: color)
            control.identifier = NSUserInterfaceItemIdentifier("color:\(hex)")
            control.target = self
            control.action = #selector(appearanceColorSelected(_:))
            control.isSelected = currentHex == hex
            control.toolTip = "Set node color to \(name) (\(hex))"
            control.setAccessibilityLabel(control.toolTip)
            return control
        }
        let colorRow = AppearanceControls.colorRow(swatches)
        inspectorStack.addArrangedSubview(colorRow)
        colorRow.widthAnchor.constraint(equalTo: inspectorStack.widthAnchor).isActive = true
        let captionRow = NSStackView()
        captionRow.orientation = .horizontal
        captionRow.alignment = .centerY
        captionRow.spacing = 6
        let caption = NSTextField(labelWithString: currentHex.map(AppearanceControls.colorCaption) ?? "Module color")
        caption.font = .systemFont(ofSize: 11)
        caption.textColor = StudioTheme.textSecondary
        caption.lineBreakMode = .byTruncatingTail
        caption.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        captionRow.addArrangedSubview(caption)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        captionRow.addArrangedSubview(spacer)
        // One well for every rebuild, so the color panel keeps feeding it while the inspector refreshes.
        let well = inspectorColorWell
        well.identifier = NSUserInterfaceItemIdentifier("customColor")
        if !well.isActive {
            well.color = currentHex.flatMap(NodeAppearance.color(from:)) ?? forceGraph.color(forModule: node.module ?? "Root", override: nil)
        }
        well.toolTip = "Choose a custom color"
        well.setAccessibilityLabel("Custom node color")
        well.target = self
        well.action = #selector(appearanceCustomColorSelected(_:))
        captionRow.addArrangedSubview(well)
        inspectorStack.addArrangedSubview(captionRow)
        captionRow.widthAnchor.constraint(equalTo: inspectorStack.widthAnchor).isActive = true
        inspectorStack.setCustomSpacing(12, after: captionRow)
        addInspectorText("Symbol", font: .systemFont(ofSize: 11, weight: .medium))
        let symbols = NodeAppearance.presetSymbols.flatMap { $0 }.map { name -> AppearanceSymbolButton in
            let control = AppearanceSymbolButton(symbolName: name)
            control.identifier = NSUserInterfaceItemIdentifier("symbol:\(name)")
            control.target = self
            control.action = #selector(appearanceSymbolSelected(_:))
            control.isSelected = node.symbolName == name
            control.toolTip = "Set SF Symbol to \(name)"
            control.setAccessibilityLabel(control.toolTip)
            return control
        }
        let symbolGrid = AppearanceControls.symbolGrid(symbols)
        inspectorStack.addArrangedSubview(symbolGrid)
        symbolGrid.widthAnchor.constraint(equalTo: inspectorStack.widthAnchor).isActive = true
        addInspectorText(node.symbolName ?? "Default symbol", font: .systemFont(ofSize: 11), color: StudioTheme.textSecondary)
    }

    @objc private func nodeTypeSelected(_ sender: NSPopUpButton) {
        do {
            let document = try editableDocument()
            guard let id = canvas.selectedNodeID, let type = sender.selectedItem?.representedObject as? String else { return }
            try document.setNodeType(id, to: type)
            refreshEditedMap(selecting: id)
        } catch { showMapError(error) }
    }

    @objc func editNodeTypeAction() {
        do {
            let document = try editableDocument()
            guard let id = canvas.selectedNodeID, let node = document.map.nodes.first(where: { $0.id == id }),
                  let type = document.map.resolvedNodeTypes.first(where: { $0.id == document.map.nodeType(of: node) }) else {
                throw ProjectMap.MapError.invalid("Select a node to edit its type.")
            }
            guard let values = MapEditorDialogs.nodeType(type) else { return }
            try document.updateNodeType(type.id, colorHex: values.colorHex, shape: values.shape, symbol: values.symbol)
            refreshEditedMap(selecting: id)
        } catch { showMapError(error) }
    }

    @objc private func appearanceColorSelected(_ sender: NSButton) {
        updateSelectedAppearance(colorHex: sender.identifier?.rawValue.replacingOccurrences(of: "color:", with: ""))
    }

    @objc private func appearanceCustomColorSelected(_ sender: NSColorWell) {
        do {
            updateSelectedAppearance(colorHex: try NodeAppearance.hex(from: sender.color.withAlphaComponent(1)))
        } catch { showMapError(error) }
    }

    @objc private func appearanceSymbolSelected(_ sender: NSButton) {
        updateSelectedAppearance(symbolName: sender.identifier?.rawValue.replacingOccurrences(of: "symbol:", with: ""))
    }

    private func updateSelectedAppearance(colorHex: String? = nil, symbolName: String? = nil) {
        do {
            let document = try editableDocument()
            guard let id = canvas.selectedNodeID, colorHex != nil || symbolName != nil else {
                throw ProjectMap.MapError.invalid("Select a node and an appearance.")
            }
            try document.updateAppearance(id, colorHex: colorHex, symbolName: symbolName)
            refreshEditedMap(selecting: id)
        } catch { showMapError(error) }
    }

    private func addProjectRelations(_ title: String, nodes: [ProjectMap.Node]) {
        addInspectorSubheading(title, count: nodes.count)
        if nodes.isEmpty { addInspectorText("None detected.", color: StudioTheme.textTertiary) }
        for node in nodes {
            let module = canvas.node(for: node.id)?.moduleName ?? node.module ?? "Root"
            let link = addInspectorLink(node.name, caption: node.line.map { "L\($0)" }, id: node.id, module: module,
                                        action: #selector(projectFunctionSelected(_:)))
            link.toolTip = "\(node.path):\(node.line ?? 0)"
        }
    }

    @discardableResult
    private func addInspectorLink(_ title: String, caption: String?, id: String, module: String, action: Selector) -> NSButton {
        let link = InspectorLinkButton(title: title, caption: caption,
                                       color: forceGraph.color(forModule: module, override: canvas.node(for: id)?.colorOverride),
                                       target: self, action: action)
        link.identifier = NSUserInterfaceItemIdentifier(id)
        inspectorStack.addArrangedSubview(link)
        link.widthAnchor.constraint(equalTo: inspectorStack.widthAnchor).isActive = true
        return link
    }

    private func addInspectorSubheading(_ title: String, count: Int) {
        let row = NSStackView(views: [StudioTheme.label(title, size: 12, weight: .semibold, color: StudioTheme.textTertiary),
                                      InspectorChip("\(count)", color: StudioTheme.textTertiary)])
        row.orientation = .horizontal
        row.spacing = 6
        inspectorStack.addArrangedSubview(row)
    }

    func loadProjectMap(_ map: ProjectMap) throws {
        try map.validate()
        navigationHistory.removeAll()
        expandedModules.removeAll()
        expandedForSelection = nil
        navigatorQuery = ""
        projectDisplay = ProjectGraphDisplay(map: map)
        hiddenNodeTypes = projectDisplay?.defaultHiddenTypes ?? []
        hiddenLinkTypes = []
        showProjectGraph()
        if isViewLoaded { graphOptions.refresh() }
        let history = MapTimeline.keys(for: map, mapURL: document?.url)
        forceGraph.setTimeline(history.keys.isEmpty ? nil : ForceGraphTimeline(keys: history.keys, isDate: history.isDate))
        updateTitlebar()
    }

    private func showProjectGraph(focusing id: String? = nil, refit: Bool = true, filesOnly: Bool = false) {
        guard let display = projectDisplay else { return }
        showsFileGraph = filesOnly
        let graph = display.graph(allNodes: !filesOnly, hiddenTypes: filesOnly ? [] : hiddenNodeTypes,
                                  hiddenLinkTypes: filesOnly ? [] : hiddenLinkTypes)
        replacingCanvasGraph = true
        canvas.setProjectGraph(nodes: graph.nodes, edges: graph.edges, modules: graph.modules,
                               preservePositions: true, refit: refit)
        replacingCanvasGraph = false
        replaceGraphState()
        showInspector()
        updateStatusCaption()
        rebuildModules()
        search(searchField.stringValue)
        if let id { canvas.focusOnNode(id, targetZoom: 0.95) }
    }

    /// What the open map holds, or how to get one.
    private func updateStatusCaption() {
        guard let display = projectDisplay else {
            canvas.statusCaption = "Open or create a map"
            canvas.needsDisplay = true
            return
        }
        let statistics = display.statistics
        canvas.statusCaption = statistics.declarations > 0 || statistics.callLinks > 0
            ? statistics.caption
            : "\(display.map.project)  •  Editable graph"
        canvas.needsDisplay = true
    }

    /// Node types not drawn, such as properties; one set for the canvas, the memory graph and the options popover.
    private(set) var hiddenNodeTypes: Set<String> = []

    /// The map's node types with how many nodes each has.
    var nodeTypeCounts: [(type: GraphNodeType, count: Int)] { projectDisplay?.typeCounts ?? [] }

    /// Link types not drawn, such as conformances.
    private(set) var hiddenLinkTypes: Set<String> = []

    /// The map's link types with how many links each has.
    var linkTypeCounts: [(type: GraphLinkType, count: Int)] { projectDisplay?.linkTypeCounts ?? [] }

    func setLinkType(_ id: String, hidden: Bool) {
        guard hidden != hiddenLinkTypes.contains(id) else { return }
        if hidden { hiddenLinkTypes.insert(id) } else { hiddenLinkTypes.remove(id) }
        if !showsFileGraph { showProjectGraph(refit: false) }
        graphOptions.refresh()
    }

    func setNodeType(_ id: String, hidden: Bool) {
        guard hidden != hiddenNodeTypes.contains(id) else { return }
        if hidden { hiddenNodeTypes.insert(id) } else { hiddenNodeTypes.remove(id) }
        if !showsFileGraph { showProjectGraph(refit: false) }
        graphOptions.refresh()
    }

    private func addAppearanceRow() {
        let label = StudioTheme.label("Studio Appearance", color: StudioTheme.textSecondary)
        let row = NSStackView(views: [label, NSView(), AppearancePicker()])
        row.orientation = .horizontal
        row.alignment = .centerY
        inspectorStack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: inspectorStack.widthAnchor).isActive = true
    }

    private func addInspectorSection(_ title: String) {
        if let last = inspectorStack.arrangedSubviews.last { inspectorStack.setCustomSpacing(InspectorCardStack.padding * 2 + 4, after: last) }
        let label = StudioTheme.sectionLabel(title)
        inspectorStack.addArrangedSubview(label)
        inspectorStack.setCustomSpacing(8, after: label)
    }

    private func addInspectorText(
        _ text: String,
        font: NSFont = .systemFont(ofSize: 12),
        color: NSColor = StudioTheme.textPrimary
    ) {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = font
        label.textColor = color
        label.isSelectable = true
        inspectorStack.addArrangedSubview(label)
        label.widthAnchor.constraint(equalTo: inspectorStack.widthAnchor).isActive = true
    }

    private func addRelations(_ title: String, nodes: [CallMapNode]) {
        addInspectorSubheading(title, count: nodes.count)
        if nodes.isEmpty { addInspectorText("None", color: StudioTheme.textTertiary) }
        for node in nodes {
            let link = addInspectorLink(node.title, caption: node.moduleName, id: node.id, module: node.moduleName,
                                        action: #selector(relationSelected(_:)))
            link.toolTip = node.filePath
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { navigatorRows.count }

    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
        layoutSplit()
    }

    func splitView(_ splitView: NSSplitView, shouldHideDividerAt dividerIndex: Int) -> Bool {
        guard splitView.subviews.count == 3 else { return false }
        return splitView.subviews[dividerIndex == 0 ? 0 : 2].isHidden
    }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        // Only a divider drag changes the remembered widths.
        guard notification.userInfo?["NSSplitViewDividerIndex"] != nil, panelTimer == nil, splitView.subviews.count == 3 else { return }
        if panelProgress[0] == 1 { panelWidths[0] = splitView.subviews[0].frame.width }
        if panelProgress[1] == 1 { panelWidths[1] = splitView.subviews[2].frame.width }
    }

    /// Lays out navigation, graph and details. Window resizes go to the graph; the side panels keep their widths
    /// unless the graph would get narrower than `minimumCenter`. A panel that is sliding in or out keeps its full width
    /// and moves past the edge, so its content never squeezes.
    private func layoutSplit() {
        guard splitView.subviews.count == 3 else {
            splitView.adjustSubviews()
            return
        }
        let shows = [panelTargets[0] || panelProgress[0] > 0, panelTargets[1] || panelProgress[1] > 0]
        splitView.subviews[0].isHidden = !shows[0]
        splitView.subviews[2].isHidden = !shows[1]
        let divider = splitView.dividerThickness
        let height = splitView.bounds.height
        // Whole points: a fractional width with a rounded position leaves a panel past the split view's edge.
        var widths = [shows[0] ? panelWidths[0].rounded() : 0, shows[1] ? panelWidths[1].rounded() : 0]
        let total = max(0, splitView.bounds.width - (shows[0] ? divider : 0) - (shows[1] ? divider : 0))
        let minimumCenter: CGFloat = 360
        if total - widths[0] - widths[1] < minimumCenter {
            let sides = max(1, widths[0] + widths[1])
            let available = max(0, total - minimumCenter)
            if shows[0] { widths[0] = max(170, (widths[0] * available / sides).rounded(.down)) }
            if shows[1] { widths[1] = max(220, shows[0] ? available - widths[0] : available) }
        }
        let left = (widths[0] * panelProgress[0]).rounded()
        let right = (widths[1] * panelProgress[1]).rounded()
        let leftDivider = shows[0] ? divider : 0
        let center = max(0, total - left - right)
        splitView.subviews[0].frame = NSRect(x: left - widths[0], y: 0, width: widths[0], height: height)
        splitView.subviews[1].frame = NSRect(x: left + leftDivider, y: 0, width: center, height: height)
        splitView.subviews[2].frame = NSRect(x: left + leftDivider + center + (shows[1] ? divider : 0), y: 0,
                                             width: widths[1], height: height)
        splitView.needsDisplay = true
        placeBottomBar()
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        dividerIndex == 0 ? 170 : splitView.subviews[0].frame.maxX + splitView.dividerThickness + 350
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        dividerIndex == 0 ? splitView.subviews[2].frame.minX - splitView.dividerThickness - 350 : splitView.bounds.width - 220 - splitView.dividerThickness
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard navigatorRows.indices.contains(row) else { return nil }
        if case let .module(name, count) = navigatorRows[row] {
            let header = StudioTitlebarButton(frame: .zero)
            header.title = "\(name) (\(count))"
            header.image = NSImage(systemSymbolName: expandedModules.contains(name) ? "chevron.down" : "chevron.right",
                                   accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 10, weight: .medium))
            header.imagePosition = .imageLeading
            header.alignment = .left
            header.font = StudioTheme.font(12, .semibold)
            header.contentTintColor = StudioTheme.textSecondary
            header.identifier = NSUserInterfaceItemIdentifier(name)
            header.target = self
            header.action = #selector(navigatorModuleClicked(_:))
            return header
        }
        if case let .triggerCategory(category, count) = navigatorRows[row] {
            let header = StudioTitlebarButton(frame: .zero)
            header.title = "\(category.title) (\(count))"
            header.image = NSImage(systemSymbolName: collapsedTriggerCategories.contains(category) ? "chevron.right" : "chevron.down",
                                   accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 10, weight: .medium))
            header.imagePosition = .imageLeading
            header.alignment = .left
            header.font = StudioTheme.font(12, .semibold)
            header.contentTintColor = StudioTheme.textSecondary
            header.identifier = NSUserInterfaceItemIdentifier("triggerCategory:\(category.rawValue)")
            header.toolTip = category.summary
            header.target = self
            header.action = #selector(triggerCategoryClicked(_:))
            return header
        }
        if case let .trigger(listing) = navigatorRows[row] { return triggerCell(listing, row: row) }
        guard case let .node(node) = navigatorRows[row] else { return nil }
        let cell = NSTableCellView()
        let branch = SidebarBranchView()
        if row + 1 == navigatorRows.count {
            branch.isLast = true
        } else if case .module = navigatorRows[row + 1] {
            branch.isLast = true
        }
        let nodeColor = forceGraph.color(forModule: node.moduleName, override: node.colorOverride)
        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.backgroundColor = nodeColor.themed
        dot.layer?.cornerRadius = 4
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: node.sfSymbolName, accessibilityDescription: node.title)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
            ?? NSImage(systemSymbolName: "questionmark.square.dashed", accessibilityDescription: node.title)
        icon.contentTintColor = nodeColor
        let title = NSTextField(labelWithString: node.title)
        title.font = StudioTheme.font(12.5, .medium)
        title.lineBreakMode = .byTruncatingTail
        title.textColor = canvas.visibleModules.contains(node.moduleName) ? StudioTheme.textPrimary : StudioTheme.textTertiary
        let subtitle = NSTextField(labelWithString: node.subtitle)
        subtitle.font = StudioTheme.font(10.5)
        subtitle.textColor = StudioTheme.textTertiary
        subtitle.lineBreakMode = .byTruncatingTail
        let text = verticalStack()
        text.spacing = 1
        text.addArrangedSubview(title)
        text.addArrangedSubview(subtitle)
        branch.translatesAutoresizingMaskIntoConstraints = false
        dot.translatesAutoresizingMaskIntoConstraints = false
        icon.translatesAutoresizingMaskIntoConstraints = false
        text.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(branch)
        cell.addSubview(dot)
        cell.addSubview(icon)
        cell.addSubview(text)
        NSLayoutConstraint.activate([
            branch.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
            branch.topAnchor.constraint(equalTo: cell.topAnchor),
            branch.bottomAnchor.constraint(equalTo: cell.bottomAnchor),
            branch.widthAnchor.constraint(equalToConstant: 10),
            dot.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 20),
            dot.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 8),
            dot.heightAnchor.constraint(equalToConstant: 8),
            icon.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 10),
            icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 17),
            icon.heightAnchor.constraint(equalToConstant: 17),
            text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            title.widthAnchor.constraint(equalTo: text.widthAnchor),
            subtitle.widthAnchor.constraint(equalTo: text.widthAnchor),
        ])
        cell.toolTip = "\(node.moduleName) — \(node.filePath)"
        return cell
    }

    /// A trigger in the sidebar of the Tree view: its category's symbol and its module's color, `Owner.name`, and the
    /// module with the counts of the trigger's own conditions and calls.
    private func triggerCell(_ listing: TriggerListing, row: Int) -> NSView {
        let cell = NSTableCellView()
        let branch = SidebarBranchView()
        if row + 1 == navigatorRows.count {
            branch.isLast = true
        } else if case .triggerCategory = navigatorRows[row + 1] {
            branch.isLast = true
        }
        let module = listing.module ?? "Root"
        let color = forceGraph.color(forModule: module)
        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.backgroundColor = color.themed
        dot.layer?.cornerRadius = 4
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: Self.triggerSymbol(listing.category), accessibilityDescription: listing.category.title)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
        icon.contentTintColor = color
        // The owner is dimmed and gives way first: a narrow sidebar keeps the function's name.
        let title = NSTextField(labelWithString: listing.title)
        let truncatesHead = NSMutableParagraphStyle()
        truncatesHead.lineBreakMode = .byTruncatingHead
        let attributedTitle = NSMutableAttributedString(string: listing.title, attributes: [
            .font: StudioTheme.font(12.5, .medium), .foregroundColor: StudioTheme.textPrimary, .paragraphStyle: truncatesHead,
        ])
        if let dot = listing.title.lastIndex(of: ".") {
            let owner = NSRange(listing.title.startIndex...dot, in: listing.title)
            attributedTitle.addAttributes([.foregroundColor: StudioTheme.textTertiary, .font: StudioTheme.font(12.5)], range: owner)
        }
        title.attributedStringValue = attributedTitle
        title.lineBreakMode = .byTruncatingHead
        title.maximumNumberOfLines = 1
        // The counts use the Tree view's marks: a diamond for conditions, an arrow for calls.
        let counts = Self.counted(listing.conditions, "condition") + ", " + Self.counted(listing.actions, "action")
        let subtitle = NSTextField(labelWithString: "")
        let small = StudioTheme.font(10.5)
        let attributedSubtitle = NSMutableAttributedString(string: module + "   ", attributes: [.font: small, .foregroundColor: StudioTheme.textTertiary])
        for (mark, kind, count) in [("◆ ", FlowTreeRow.Kind.condition, listing.conditions), ("→ ", .action, listing.actions)] {
            attributedSubtitle.append(NSAttributedString(string: mark, attributes: [
                .font: StudioTheme.font(9.5, .bold), .foregroundColor: FlowTreeDocumentView.style(for: kind).color,
            ]))
            attributedSubtitle.append(NSAttributedString(string: "\(count)   ", attributes: [.font: small, .foregroundColor: StudioTheme.textSecondary]))
        }
        let truncatesTail = NSMutableParagraphStyle()
        truncatesTail.lineBreakMode = .byTruncatingTail
        attributedSubtitle.addAttribute(.paragraphStyle, value: truncatesTail, range: NSRange(location: 0, length: attributedSubtitle.length))
        subtitle.attributedStringValue = attributedSubtitle
        subtitle.setAccessibilityLabel("\(module), \(counts)")
        subtitle.lineBreakMode = .byTruncatingTail
        subtitle.maximumNumberOfLines = 1
        let text = verticalStack()
        text.spacing = 1
        text.addArrangedSubview(title)
        text.addArrangedSubview(subtitle)
        for view in [branch, dot, icon, text] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(view)
        }
        NSLayoutConstraint.activate([
            branch.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
            branch.topAnchor.constraint(equalTo: cell.topAnchor),
            branch.bottomAnchor.constraint(equalTo: cell.bottomAnchor),
            branch.widthAnchor.constraint(equalToConstant: 10),
            dot.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 20),
            dot.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 8),
            dot.heightAnchor.constraint(equalToConstant: 8),
            icon.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 10),
            icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 17),
            icon.heightAnchor.constraint(equalToConstant: 17),
            text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            title.widthAnchor.constraint(equalTo: text.widthAnchor),
            subtitle.widthAnchor.constraint(equalTo: text.widthAnchor),
        ])
        cell.toolTip = "\(listing.title)\n\(listing.category.summary)\n\(module) · \(counts)"
        return cell
    }

    private static func triggerSymbol(_ category: TriggerCategory) -> String {
        switch category {
        case .entryPoint: "bolt.fill"
        case .systemCallback: "bell.fill"
        case .uiEvent: "hand.tap.fill"
        case .unreferenced: "circle.dashed"
        }
    }

    /// `1 condition`, `3 actions`.
    static func counted(_ count: Int, _ noun: String) -> String { "\(count) \(noun)\(count == 1 ? "" : "s")" }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = SidebarRowView()
        if navigatorRows.indices.contains(row), case let .node(node) = navigatorRows[row] {
            rowView.indicatorColor = node.color
        } else if navigatorRows.indices.contains(row), case let .trigger(listing) = navigatorRows[row] {
            rowView.indicatorColor = forceGraph.color(forModule: listing.module ?? "Root")
        }
        return rowView
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = nodeTable.selectedRow
        guard !synchronizingSelection, navigatorRows.indices.contains(row) else { return }
        if case let .trigger(listing) = navigatorRows[row] {
            selectNavigatorTrigger(listing.id)
        } else if case let .node(node) = navigatorRows[row] {
            focusNode(node.id)
        }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        guard navigatorRows.indices.contains(row) else { return false }
        switch navigatorRows[row] {
        case .node, .trigger: return true
        case .module, .triggerCategory: return false
        }
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard navigatorRows.indices.contains(row) else { return 40 }
        switch navigatorRows[row] {
        case .module, .triggerCategory: return 28
        case .node, .trigger: return 40
        }
    }
    func controlTextDidChange(_ notification: Notification) { search(searchField.stringValue) }
    func controlTextDidBeginEditing(_ notification: Notification) { searchShortcutLabel.isHidden = true }
    func controlTextDidEndEditing(_ notification: Notification) { searchShortcutLabel.isHidden = !searchField.stringValue.isEmpty }
    /// Reveals the navigation panel and puts the keyboard in its search field.
    @objc func focusSearch() {
        if !isNavigationVisible { setNavigationVisible(true, persist: false) }
        if viewMode == .flow { return flowLibrary.focusSearch() }
        view.window?.makeFirstResponder(searchField)
    }
    /// Return in the search field: roots the tree at the first trigger listed in Tree mode, else focuses the first match.
    @objc func commitSearch() {
        if navigatorShowsTriggers {
            let first = navigatorRows.lazy.compactMap { if case let .trigger(listing) = $0 { return listing.id } else { return nil } }.first
            if let first { selectNavigatorTrigger(first) }
            return
        }
        if let first = filteredNodes.first { focusNode(first.id) }
    }
    /// Marks the tab of the view shown; `nil` marks none, for a view the toolbar does not offer.
    private func setSelectedGraphTab(_ selected: StudioTitlebarButton?) {
        for control in graphTabs {
            control.isSelected = control === selected
            control.font = .systemFont(ofSize: 12, weight: .medium)
            control.contentTintColor = control.isSelected ? StudioTheme.textPrimary : StudioTheme.textSecondary
        }
    }

    private enum Surface { case force, memory, tree, flow, canvas }

    private func show(_ surface: Surface) {
        forceGraph.isHidden = surface != .force
        memoryGraph.isHidden = surface != .memory
        flowTree.isHidden = surface != .tree
        userFlow.isHidden = surface != .flow
        for view in canvasOverlays { view.isHidden = surface != .canvas }
        bottomBar.show(surface == .flow ? .flow : (surface == .tree ? .tree : .map))
        placeBottomBar()
        updateZoomTitle()
    }

    private func updateZoomTitle() {
        let zoom = !forceGraph.isHidden ? forceGraph.zoom : (!memoryGraph.isHidden ? memoryGraph.zoom
            : (!flowTree.isHidden ? flowTree.zoom : (!userFlow.isHidden ? userFlow.zoom : canvas.zoom)))
        zoomButton.title = "\(Int((zoom * 100).rounded()))%"
    }

    /// Switches the center panel to one of its views: a force graph mode, the memory graph or the canvas.
    func setViewMode(_ mode: StudioViewMode) {
        let switchesOutline = (viewMode == .tree) != (mode == .tree) || (viewMode == .flow) != (mode == .flow)
        viewMode = mode
        defer { if switchesOutline { updateNavigatorForViewMode() } }
        setSelectedGraphTab(graphTabs.first(where: { $0.tag == mode.rawValue }))
        if let graphMode = mode.graphMode {
            if mode == .local {
                if !graphState.isLocal { setGraphScopeLocal(true) }
            } else if graphState.isLocal {
                setGraphScopeLocal(false)
            }
            forceGraph.setMode(graphMode)
            updateGraphScope()
            show(.force)
            view.window?.makeFirstResponder(forceGraph)
        } else if mode == .memory {
            if graphState.isLocal { setGraphScopeLocal(false) }
            show(.memory)
            if canvas.selectedNodeID == nil, let hub = hubNodeID() { selectFromForceGraph(hub) }
            memoryGraph.focus(canvas.selectedNodeID)
            view.window?.makeFirstResponder(memoryGraph)
        } else if mode == .tree {
            if graphState.isLocal { setGraphScopeLocal(false) }
            show(.tree)
            // The selection roots the tree; without one it starts at the app's entry point.
            if let selected = canvas.selectedNodeID, flowTree.model.hasFlow(selected) {
                flowTree.focus(selected)
            } else {
                flowTree.rootAtEntryPoint()
            }
            view.window?.makeFirstResponder(flowTree.focusView)
        } else if mode == .flow {
            if graphState.isLocal { setGraphScopeLocal(false) }
            show(.flow)
            userFlow.select(canvas.selectedNodeID)
            view.window?.makeFirstResponder(userFlow.documentView)
        } else {
            if canvasScopeIsStale {
                canvas.setVisibleNodeIDs(graphState.localScope)
                canvasScopeIsStale = false
            }
            show(.canvas)
            switch mode {
            case .symbols: canvas.setNodeStyle(.symbols)
            case .cards: canvas.setNodeStyle(.cards)
            default: canvas.setNodeStyle(.compact)
            }
            view.window?.makeFirstResponder(canvas)
        }
        placeDetailCard()
    }

    /// The most connected node, used when a view needs a selection and there is none.
    private func hubNodeID() -> String? {
        var degree: [String: Int] = [:]
        for edge in canvas.edges {
            degree[edge.from, default: 0] += 1
            degree[edge.to, default: 0] += 1
        }
        return degree.max { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }?.key ?? canvas.nodes.first?.id
    }

    private func selectFromForceGraph(_ id: String?) {
        selectingFromForceGraph = true
        defer { selectingFromForceGraph = false }
        if let id, canvas.node(for: id) != nil {
            canvas.selectNode(id)
            if let id = canvas.selectedNodeID, navigationHistory.last != id {
                navigationHistory.append(id)
            }
        } else {
            canvas.selectNode(nil)
        }
    }

    @objc private func selectGraphTab(_ sender: StudioTitlebarButton) {
        guard let mode = StudioViewMode(rawValue: sender.tag) else { return }
        setViewMode(mode)
    }
    @objc private func selectTool() { setPanTool(false) }
    @objc private func panTool() { setPanTool(true) }
    @objc private func showZoomMenu(_ sender: NSButton) {
        zoomMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height), in: sender)
    }
    @objc private func selectZoom(_ sender: NSMenuItem) {
        guard let percent = sender.representedObject as? Int else { return }
        applyZoom { _ in CGFloat(percent) / 100 }
    }
    @objc private func navigatorModuleClicked(_ sender: NSButton) {
        guard let module = sender.identifier?.rawValue else { return }
        toggleNavigatorModule(module)
    }

    @objc private func triggerCategoryClicked(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue.split(separator: ":").last.flatMap({ Int($0) }),
              let category = TriggerCategory(rawValue: raw) else { return }
        toggleNavigatorTriggerCategory(category)
    }

    @objc private func toggleModulesSection(_ sender: NSButton) {
        moduleContents.isHidden.toggle()
        setDisclosure(sender, expanded: !moduleContents.isHidden)
    }

    @objc private func toggleNodesSection(_ sender: NSButton) {
        nodeScroll.isHidden.toggle()
        sidebarFiller.isHidden = !nodeScroll.isHidden
        setDisclosure(sender, expanded: !nodeScroll.isHidden)
    }

    @objc private func showAllModules(_ sender: Any?) { showAll() }

    @objc private func showNoModules(_ sender: Any?) { showNone() }

    /// A click shows or hides the module; an Option-click shows only that module.
    @objc private func moduleTagClicked(_ sender: ModuleTagButton) {
        if NSApp.currentEvent?.modifierFlags.contains(.option) == true {
            showModuleGroup(sender.module)
        } else {
            setModuleVisible(sender.module, visible: !sender.isOn)
        }
    }

    @objc private func showPaths(_ sender: NSButton) {
        let menu = NSMenu(title: "Paths")
        let start = NSMenuItem(title: "Find Path From Selection", action: #selector(startPathAction), keyEquivalent: "")
        start.target = self
        start.isEnabled = canvas.selectedNodeID != nil
        menu.addItem(start)
        if pathStartID != nil {
            let clear = NSMenuItem(title: "Clear Path", action: #selector(clearPathAction), keyEquivalent: "")
            clear.target = self
            menu.addItem(clear)
        }
        menu.addItem(.separator())
        for (title, outgoing) in [("Incoming", false), ("Outgoing", true)] {
            let header = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            let entries = paths(outgoing: outgoing)
            if entries.isEmpty {
                let empty = NSMenuItem(title: canvas.selectedNodeID == nil ? "Select a node first" : "No connected nodes",
                                       action: nil, keyEquivalent: "")
                empty.isEnabled = false
                menu.addItem(empty)
            }
            for entry in entries {
                let via = canvas.node(for: entry.via)?.title ?? entry.via
                let item = NSMenuItem(title: "\(entry.node.title) · \(entry.depth) hop\(entry.depth == 1 ? "" : "s") · via \(via)",
                                      action: #selector(pathOrHistorySelected(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = entry.node.id
                menu.addItem(item)
            }
            if !outgoing { menu.addItem(.separator()) }
        }
        let nodes = projectDisplay?.nodesByID ?? [:]
        let visited = navigationHistory.reversed().compactMap { id in nodes[id].map { (id, $0.name) } }.prefix(15)
        if !visited.isEmpty {
            menu.addItem(.separator())
            let header = NSMenuItem(title: "Recently visited", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            for (id, name) in visited {
                let item = NSMenuItem(title: name, action: #selector(pathOrHistorySelected(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = id
                menu.addItem(item)
            }
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height), in: sender)
    }

    @objc private func pathOrHistorySelected(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        focusNode(id)
    }

    @objc private func saveFromToolbar() { _ = saveMap() }
    @objc private func exportImage() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "\(document?.url?.deletingPathExtension().lastPathComponent ?? "GraphViewStudio").png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try exportCanvas(to: url)
        } catch { showMapError(error) }
    }
    private func showAll() {
        applyVisibleModules(Set(canvas.orderedModules))
        rebuildModules()
        reloadNavigator()
    }
    private func showNone() {
        applyVisibleModules([])
        rebuildModules()
        reloadNavigator()
    }
    @objc private func relationSelected(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        focusNode(id)
    }
    @objc private func projectFunctionSelected(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        focusNode(id)
    }
    @objc func showProjectFiles() { showProjectGraph(filesOnly: true) }

    @discardableResult
    func newMap() -> Bool {
        guard confirmDocumentReplacement() else { return false }
        loadViewIfNeeded()
        let newDocument = StudioMapDocument.newMap()
        document = newDocument
        searchField.stringValue = ""
        do {
            try loadProjectMap(newDocument.map)
            onDocumentChanged?()
            return true
        } catch {
            showMapError(error)
            return false
        }
    }

    func closeMap() -> Bool {
        guard confirmDocumentReplacement() else { return false }
        loadViewIfNeeded()
        document = nil
        projectDisplay = nil
        forceGraph.setTimeline(nil)
        navigationHistory.removeAll()
        expandedModules.removeAll()
        expandedForSelection = nil
        navigatorQuery = ""
        canvas.setProjectGraph(nodes: [], edges: [], modules: [], preservePositions: true)
        canvas.statusCaption = "Open or create a map"
        replaceGraphState()
        rebuildModules()
        search("")
        showInspector()
        updateTitlebar()
        onDocumentChanged?()
        return true
    }

    func confirmDocumentReplacement() -> Bool {
        if isGenerating {
            showMapError(ProjectMap.MapError.invalid("Wait for map generation to finish."))
            return false
        }
        guard let document, document.isEdited else { return true }
        let alert = NSAlert()
        alert.messageText = "Save changes to this map?"
        alert.informativeText = "Your changes will be lost if you don't save them."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Don't Save")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return saveMap()
        case .alertSecondButtonReturn: return true
        default: return false
        }
    }

    @discardableResult
    func saveMap(asNew: Bool = false) -> Bool {
        guard let document else {
            showMapError(ProjectMap.MapError.invalid("Create or open a map before saving."))
            return false
        }
        var destination = asNew ? nil : document.url
        if destination == nil {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.json]
            panel.nameFieldStringValue = document.url?.lastPathComponent ?? "Untitled Map.json"
            guard panel.runModal() == .OK, let url = panel.url else { return false }
            destination = url
        }
        guard let destination else { return false }
        do {
            try document.save(to: destination)
            updateTitlebar()
            onDocumentChanged?()
            onMapOpened?(destination)
            return true
        } catch {
            showMapError(error)
            return false
        }
    }

    private func editableDocument() throws -> StudioMapDocument {
        guard !isGenerating else {
            throw ProjectMap.MapError.invalid("Wait for map generation to finish.")
        }
        guard let document else {
            throw ProjectMap.MapError.invalid("Create or open a map before editing.")
        }
        return document
    }

    private func refreshEditedMap(selecting id: String?) {
        guard let document else { return }
        projectDisplay = ProjectGraphDisplay(map: document.map)
        let remainingIDs = Set(document.map.nodes.map(\.id))
        navigationHistory.removeAll { !remainingIDs.contains($0) }
        let functionID = id.flatMap { selected in
            document.map.nodes.first { $0.id == selected && $0.kind == .function }?.id
        }
        showProjectGraph(focusing: functionID, refit: false)
        if let id, functionID == nil { canvas.selectNode(id) }
        updateTitlebar()
        onDocumentChanged?()
    }

    @objc func addNodeAction() {
        do {
            let document = try editableDocument()
            guard let values = MapEditorDialogs.node(nil) else { return }
            let id = try document.addNode(title: values.title, module: values.module, documentation: values.documentation,
                                          colorHex: values.colorHex, symbolName: values.symbolName)
            refreshEditedMap(selecting: id)
        } catch { showMapError(error) }
    }

    @objc func editNodeAction() {
        do {
            let document = try editableDocument()
            guard let id = canvas.selectedNodeID, let node = document.map.nodes.first(where: { $0.id == id }) else {
                throw ProjectMap.MapError.invalid("Select a node to edit.")
            }
            guard let values = MapEditorDialogs.node(node) else { return }
            try document.updateNode(id, title: values.title, module: values.module, documentation: values.documentation,
                                    colorHex: values.colorHex, symbolName: values.symbolName)
            refreshEditedMap(selecting: id)
        } catch { showMapError(error) }
    }

    @objc func deleteNodeAction() {
        do {
            let document = try editableDocument()
            guard let id = canvas.selectedNodeID, let node = document.map.nodes.first(where: { $0.id == id }) else {
                throw ProjectMap.MapError.invalid("Select a node to delete.")
            }
            let alert = NSAlert()
            alert.messageText = "Delete \(node.name)?"
            alert.informativeText = node.kind == .file
                ? "Functions in this file and their connections will also be deleted from the map. Source files are not changed."
                : "Connections to this node will also be deleted."
            alert.addButton(withTitle: "Delete")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            try document.removeNode(id)
            refreshEditedMap(selecting: nil)
        } catch { showMapError(error) }
    }

    @objc func addConnectionAction() {
        do {
            let document = try editableDocument()
            guard !document.map.nodes.isEmpty else {
                throw ProjectMap.MapError.invalid("Add a node before creating a connection.")
            }
            guard let (from, to, label) = MapEditorDialogs.connection(nodes: document.map.nodes, selectedID: canvas.selectedNodeID) else { return }
            try document.connect(from: from, to: to, label: label)
            refreshEditedMap(selecting: canvas.selectedNodeID)
        } catch { showMapError(error) }
    }

    /// Asks for the name of a port added with a card's `+`; replaced in tests.
    var portNamePrompt: () -> String? = { MapEditorDialogs.portName() }

    /// A wire dropped in the Cards view: a link between the two rows, added to the map.
    func connectPorts(_ source: CardAnchor, _ target: CardAnchor) {
        guard CardPortLayout.canConnect(source, target, existing: canvas.edges) else { return }
        do {
            let document = try editableDocument()
            try document.connect(from: source.nodeID, to: target.nodeID, label: nil,
                                 sourcePort: source.port, targetPort: target.port)
            try reloadProjectMap(document.map)
            onDocumentChanged?()
        } catch { showMapError(error) }
    }

    /// A card's `+`: a new row on a node drawn by hand.
    func addPort(to id: String) {
        do {
            let document = try editableDocument()
            guard let name = portNamePrompt() else { return }
            _ = try document.addPort(to: id, named: name)
            try reloadProjectMap(document.map)
            onDocumentChanged?()
        } catch { showMapError(error) }
    }

    @objc func deleteConnectionAction() {
        do {
            let document = try editableDocument()
            guard let id = canvas.selectedNodeID else {
                throw ProjectMap.MapError.invalid("Select a node to delete one of its connections.")
            }
            let edges = document.map.edges.filter { $0.kind != .contains && ($0.from == id || $0.to == id) }
            guard !edges.isEmpty else {
                throw ProjectMap.MapError.invalid("The selected node has no connections.")
            }
            guard let edge = MapEditorDialogs.chooseConnection(edges, nodes: document.map.nodes, editing: false) else { return }
            try document.removeConnection(edge)
            refreshEditedMap(selecting: id)
        } catch { showMapError(error) }
    }

    @objc func editConnectionAction() {
        do {
            let document = try editableDocument()
            guard let id = canvas.selectedNodeID else {
                throw ProjectMap.MapError.invalid("Select a node to edit one of its connections.")
            }
            let edges = document.map.edges.filter { $0.kind != .contains && ($0.from == id || $0.to == id) }
            guard !edges.isEmpty else {
                throw ProjectMap.MapError.invalid("The selected node has no editable connections.")
            }
            guard let edge = MapEditorDialogs.chooseConnection(edges, nodes: document.map.nodes, editing: true),
                  let (from, to, label) = MapEditorDialogs.connection(nodes: document.map.nodes, selectedID: id, existing: edge) else { return }
            try document.updateConnection(edge, from: from, to: to, label: label)
            refreshEditedMap(selecting: id)
        } catch { showMapError(error) }
    }

    func openMap(at url: URL) throws {
        let opened = try StudioMapDocument.open(at: url)
        loadViewIfNeeded()
        document = opened
        searchField.stringValue = ""
        try loadProjectMap(opened.map)
        onDocumentChanged?()
        onMapOpened?(url)
    }

    @objc func openProjectMap() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard confirmDocumentReplacement() else { return }
        do {
            try openMap(at: url)
        } catch {
            showMapError(error)
        }
    }
    /// Writes the open map in the neutral JSON format (see the package README).
    func exportGraph(to url: URL) throws {
        guard let document else { throw ProjectMap.MapError.invalid("Open a map first.") }
        try JSONGraphSource.export(GraphDocument(map: document.map), to: url)
    }

    @objc func exportGraphAction() {
        guard let document else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "\(document.map.project).graph.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try exportGraph(to: url) } catch { showMapError(error) }
    }

    /// Opens a folder of Markdown notes as a new, unsaved map: notes are nodes and `[[links]]` are links.
    func importNotes(at folder: URL) throws {
        let map = try ProjectMap(document: MarkdownNotesGraphSource(folder: folder).load())
        loadViewIfNeeded()
        document = try StudioMapDocument.generated(map)
        searchField.stringValue = ""
        try loadProjectMap(map)
        onDocumentChanged?()
    }

    /// Asks for a notes folder; `true` when one was imported.
    @discardableResult
    func importNotesAction() -> Bool {
        let panel = NSOpenPanel()
        panel.message = "Select a folder of Markdown notes."
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        guard panel.runModal() == .OK, let folder = panel.url, confirmDocumentReplacement() else { return false }
        do {
            try importNotes(at: folder)
            return true
        } catch {
            showMapError(error)
            return false
        }
    }

    /// Maps a folder of Swift sources in three steps: the whole folder is analyzed, the user chooses what to leave
    /// out (``chooseMapSelection``), and only then the map is built and saved.
    @objc func generateProjectMap() {
        loadViewIfNeeded()
        let panel = NSOpenPanel()
        panel.message = "Select a folder containing Swift source files."
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = sourceDocumentation.root.standardizedFileURL
        guard panel.runModal() == .OK, let root = panel.url else { return }
        let directory = (try? ProjectMapGenerator.sourceDirectory(root: root)) ?? root
        guard confirmDocumentReplacement() else { return }
        let previous = document
        let previousMap = previous?.map
        setGenerating(true)
        canvas.statusCaption = "Analyzing project…"
        canvas.needsDisplay = true
        Task {
            defer { setGenerating(false) }
            do {
                let analysis = try await analyzeInBackground(directory)
                let projectPath = analysis.sourceDirectory ?? directory.standardizedFileURL.path
                guard let selection = chooseMapSelection(analysis, selectionStore.selection(forProjectAt: projectPath)) else {
                    updateStatusCaption()
                    return
                }
                selectionStore.remember(selection, forProjectAt: projectPath)
                let map = try ProjectMapGenerator.map(from: chosenAnalysis(analysis), selection: selection)
                let save = NSSavePanel()
                save.allowedContentTypes = [.json]
                save.nameFieldStringValue = "\(directory.lastPathComponent).json"
                guard save.runModal() == .OK, let output = save.url else {
                    updateStatusCaption()
                    return
                }
                if previous?.map != previousMap {
                    let alert = NSAlert()
                    alert.messageText = "Replace the map changed during generation?"
                    alert.informativeText = "The current map has changed. Save it before continuing if you want to keep those changes."
                    alert.addButton(withTitle: "Replace")
                    alert.addButton(withTitle: "Cancel")
                    guard alert.runModal() == .alertFirstButtonReturn else {
                        updateStatusCaption()
                        return
                    }
                }
                let generated = try StudioMapDocument.generated(map)
                try generated.save(to: output)
                document = generated
                searchField.stringValue = ""
                try loadProjectMap(map)
                onDocumentChanged?()
                onMapOpened?(output)
            } catch {
                canvas.statusCaption = "Map generation failed."
                canvas.needsDisplay = true
                showMapError(error)
            }
        }
    }

    // MARK: Shortest path

    /// Starts looking for paths from the selected node to the next node selected.
    func startPathFromSelection() {
        guard let selected = canvas.selectedNodeID else { return }
        pathStartID = selected
        currentPath = nil
        forceGraph.highlightedPath = []
        showInspector()
    }

    func clearPath() {
        pathStartID = nil
        currentPath = nil
        forceGraph.highlightedPath = []
        showInspector()
    }

    @objc private func startPathAction() { startPathFromSelection() }
    @objc private func clearPathAction() { clearPath() }

    /// The path from the start to the selected node over the links shown, containment left out: a path through a
    /// file says only that two declarations share it.
    private func updatePath() {
        guard let start = pathStartID, let end = canvas.selectedNodeID, end != start else {
            currentPath = nil
            forceGraph.highlightedPath = []
            return
        }
        let links = canvas.edges.filter { $0.label != "contains" }.map { (from: $0.from, to: $0.to) }
        currentPath = GraphPathFinder.shortestPath(from: start, to: end, links: links)
        forceGraph.highlightedPath = currentPath?.nodes ?? []
    }

    private func addPathSection() {
        guard let start = pathStartID else { return }
        let names = projectDisplay?.nodesByID ?? [:]
        let startName = names[start]?.name ?? start
        guard canvas.selectedNodeID != start else {
            addInspectorSection("PATH")
            addInspectorText("From \(startName): select another node.", color: StudioTheme.textTertiary)
            inspectorText += "\nPATH from \(startName)"
            return
        }
        guard let path = currentPath else {
            addInspectorSection("PATH")
            addInspectorText("No path from \(startName) over the links shown.", color: StudioTheme.textTertiary)
            inspectorText += "\nNo path from \(startName)"
            return
        }
        let title = "PATH · \(path.hops) hop\(path.hops == 1 ? "" : "s")"
        addInspectorSection(title)
        inspectorText += "\n" + title
        if !path.followsDirection {
            addInspectorText("Only against the direction of some links.", color: .systemOrange)
        }
        for id in path.nodes {
            let node = names[id]
            addInspectorLink(node?.name ?? id, caption: node?.line.map { "L\($0)" }, id: id, module: node?.module ?? "Root",
                             action: #selector(projectFunctionSelected(_:)))
        }
        addInspectorAction("Clear Path", symbol: "xmark.circle", action: #selector(clearPathAction))
    }

    // MARK: Open in Xcode

    private func sourceFile(for node: ProjectMap.Node) -> URL? {
        guard let map = projectDisplay?.map else { return nil }
        return SourceOpener.fileURL(for: node.path, project: map.project, sourceDirectory: map.sourceDirectory)
    }

    private func canOpenInXcode(_ node: ProjectMap.Node) -> Bool { sourceFile(for: node) != nil }

    /// Opens the node's file in Xcode at its declaration's line.
    @discardableResult
    func openInXcode(_ id: String) -> Bool {
        guard let node = projectDisplay?.nodesByID[id], let file = sourceFile(for: node) else { return false }
        sourceOpener.run(SourceOpener.arguments(file: file, line: node.line))
        return true
    }

    @objc private func openSelectionInXcode() {
        if let id = inspectedNodeID { openInXcode(id) }
    }

    /// A button in the inspector, found by its title.
    func inspectorButton(titled title: String) -> NSButton? {
        var stack: [NSView] = [inspectorStack]
        while let view = stack.popLast() {
            if let button = view as? NSButton, button.title == title { return button }
            stack += view.subviews
        }
        return nil
    }

    // MARK: Re-analysis

    /// Shows a document and its map.
    func showDocument(_ newDocument: StudioMapDocument) throws {
        loadViewIfNeeded()
        document = newDocument
        try loadProjectMap(newDocument.map)
    }

    /// Watches the open map's source folder and refreshes the map when a Swift file changes there.
    private func updateSourceWatcher() {
        let folder = document?.map.sourceDirectory
        guard sourceWatcher?.directory.path != folder else { return }
        sourceWatcher?.stop()
        sourceWatcher = nil
        scanCache = SwiftScanCache()
        var isDirectory: ObjCBool = false
        guard let folder, FileManager.default.fileExists(atPath: folder, isDirectory: &isDirectory), isDirectory.boolValue else { return }
        let watcher = SourceWatcher(directory: URL(fileURLWithPath: folder, isDirectory: true)) { [weak self] _ in
            self?.sourcesChanged()
        }
        watcher.start()
        sourceWatcher = watcher
    }

    private func sourcesChanged() {
        // Never under a regeneration or an open dialog: the map they work on must not change under them.
        guard !isRefreshing, !isGenerating else {
            refreshPending = true
            return
        }
        guard NSApp?.modalWindow == nil else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.sourcesChanged() }
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let run = try await refreshFromSources()
                canvas.statusCaption = "Sources changed: \(run.parsed) file\(run.parsed == 1 ? "" : "s") analyzed again"
            } catch {
                canvas.statusCaption = "Sources changed but cannot be analyzed; showing the last good map"
            }
            canvas.needsDisplay = true
            if refreshPending {
                refreshPending = false
                sourcesChanged()
            }
        }
    }

    /// Analyzes the map's source folder again, parsing only changed files, and updates the open map, keeping its
    /// positions, hand-drawn nodes, styles and filters. A source with syntax errors leaves the map as it was.
    @discardableResult
    func refreshFromSources() async throws -> SwiftScanCache.Run {
        guard let document, let folder = document.map.sourceDirectory else {
            throw ProjectMap.MapError.invalid("This map was not generated from a source folder.")
        }
        isRefreshing = true
        defer { isRefreshing = false }
        let project = document.map.project
        let cache = scanCache
        let selection = document.map.selection ?? .everything
        let directory = URL(fileURLWithPath: folder, isDirectory: true)
        let provider = activeCallIndexProvider
        let step = startCompilerStep(provider)
        defer { endCompilerStep(step.control) }
        let control = step.control
        let request = CallIndexRequest(sourceDirectory: directory, progress: step.progress,
                                       isCancelled: { control?.isCancelled ?? false })
        let (generatedDocument, newCache, callResolution) = try await Task.detached(priority: .userInitiated) {
            var cache = cache
            let sources = try SwiftCodeGraphSource.readSources(in: directory, project: project)
            let analysis = try ProjectAnalysis.analyze(sources: sources, project: project, cache: &cache,
                                                       verifyingCallsWith: provider, request: request)
            // What the user left out when generating stays out.
            return (try analysis.document(for: selection), cache, analysis.callResolution)
        }.value
        scanCache = newCache
        var generated = try ProjectMap(document: generatedDocument)
        generated.sourceDirectory = folder
        generated.selection = selection.includesEverything ? nil : selection
        generated.callResolution = callResolution
        let updated = document.map.updated(with: generated)
        try document.replaceWithGenerated(updated)
        try reloadProjectMap(updated)
        onDocumentChanged?()
        return newCache.lastRun
    }

    /// Shows a changed version of the open map without resetting filters, history or the selection.
    private func reloadProjectMap(_ map: ProjectMap) throws {
        try map.validate()
        let selected = canvas.selectedNodeID
        projectDisplay = ProjectGraphDisplay(map: map)
        showProjectGraph(refit: false, filesOnly: showsFileGraph)
        if let selected, projectDisplay?.nodesByID[selected] != nil { canvas.selectNode(selected) }
        if isViewLoaded { graphOptions.refresh() }
        updateTitlebar()
    }

    func regenerateMap() {
        guard let document else {
            showMapError(ProjectMap.MapError.invalid("Open a generated map first."))
            return
        }
        guard !isGenerating else {
            showMapError(ProjectMap.MapError.invalid("Wait for map generation to finish."))
            return
        }
        let alert = NSAlert()
        alert.messageText = "Regenerate this map from Swift sources?"
        alert.informativeText = "All manual map changes, including saved edits and positions, will be replaced. The source files will not be modified."
        alert.addButton(withTitle: "Regenerate")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let directory: URL
        if let source = document.map.sourceDirectory, FileManager.default.fileExists(atPath: source) {
            directory = URL(fileURLWithPath: source, isDirectory: true)
        } else {
            let panel = NSOpenPanel()
            panel.message = "Select the Swift source folder to regenerate this map."
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            guard panel.runModal() == .OK, let url = panel.url else { return }
            directory = url
        }
        let previous = document.map
        setGenerating(true)
        canvas.statusCaption = "Analyzing project…"
        canvas.needsDisplay = true
        Task {
            defer { setGenerating(false) }
            do {
                let analysis = try await analyzeInBackground(directory)
                let projectPath = analysis.sourceDirectory ?? directory.standardizedFileURL.path
                // The map's own choice: what it left out last time, or nothing.
                guard let selection = chooseMapSelection(analysis, previous.selection ?? .everything) else {
                    updateStatusCaption()
                    return
                }
                selectionStore.remember(selection, forProjectAt: projectPath)
                let map = try ProjectMapGenerator.map(from: chosenAnalysis(analysis), selection: selection)
                if document.map != previous {
                    let changed = NSAlert()
                    changed.messageText = "Replace changes made during regeneration?"
                    changed.informativeText = "Those changes will be lost."
                    changed.addButton(withTitle: "Replace")
                    changed.addButton(withTitle: "Cancel")
                    guard changed.runModal() == .alertFirstButtonReturn else { return }
                }
                try document.replaceWithGenerated(map)
                updateSourceWatcher()
                try loadProjectMap(map)
                onDocumentChanged?()
            } catch {
                canvas.statusCaption = "Map regeneration failed."
                canvas.needsDisplay = true
                showMapError(error)
            }
        }
    }

    // MARK: Compiler step

    /// Whether an analysis is building the project to verify calls; ``skipCompilerStep()`` stops it.
    var isVerifyingCalls: Bool { compilerStep != nil }

    /// Stops the build of the analysis running now; its calls are then estimated from syntax.
    func skipCompilerStep() {
        guard let compilerStep else { return }
        compilerStep.cancel()
        canvas.statusCaption = "Skipping the compiler step…"
        canvas.needsDisplay = true
    }

    /// The provider to use now: none while the user has turned the compiler step off.
    private var activeCallIndexProvider: CallIndexProvider? {
        CallVerificationPreference.isEnabled(in: preferences) ? callIndexProvider : nil
    }

    /// The analysis to map after the dialog: the syntactic one when the user turned the compiler off in it.
    private func chosenAnalysis(_ analysis: ProjectAnalysis) -> ProjectAnalysis {
        CallVerificationPreference.isEnabled(in: preferences) ? analysis : analysis.withSyntacticCalls()
    }

    /// A compiler step the user can skip, reporting its progress in the status caption; `nil` without a provider.
    private func startCompilerStep(_ provider: CallIndexProvider?) -> (control: CompilerStepControl?, progress: @Sendable (String) -> Void) {
        guard provider != nil else { return (nil, { _ in }) }
        let control = CompilerStepControl()
        compilerStep = control
        let progress: @Sendable (String) -> Void = { [weak self] message in
            Task { @MainActor [weak self] in
                guard let self, self.compilerStep === control, !control.isCancelled else { return }
                self.canvas.statusCaption = message + "  •  ⌘. skips this step"
                self.canvas.needsDisplay = true
            }
        }
        return (control, progress)
    }

    private func endCompilerStep(_ control: CompilerStepControl?) {
        if let control, compilerStep === control { compilerStep = nil }
    }

    /// Analyzes a folder in the background, verifying its calls with the compiler when the user wants it.
    private func analyzeInBackground(_ directory: URL) async throws -> ProjectAnalysis {
        let provider = activeCallIndexProvider
        let step = startCompilerStep(provider)
        defer { endCompilerStep(step.control) }
        let control = step.control
        let progress = step.progress
        return try await Task.detached(priority: .userInitiated) {
            try ProjectMapGenerator.analyzeSwiftDirectory(directory, callIndex: provider, control: control, progress: progress)
        }.value
    }

    private func setGenerating(_ generating: Bool) {
        isGenerating = generating
        updateTitlebar()
        onGenerationStateChanged?(generating)
        if !generating, refreshPending {
            refreshPending = false
            sourcesChanged()
        }
    }
    func showMapError(_ error: Error) {
        let alert = NSAlert(error: error)
        alert.runModal()
    }
    @objc private func showWelcome() { onShowWelcome?() }
    private func applyZoom(_ transform: (CGFloat) -> CGFloat) {
        if !forceGraph.isHidden {
            forceGraph.setZoom(transform(forceGraph.zoom))
        } else if !memoryGraph.isHidden {
            memoryGraph.setZoom(transform(memoryGraph.zoom))
            updateZoomTitle()
        } else if !flowTree.isHidden {
            flowTree.setZoom(transform(flowTree.zoom))
        } else if !userFlow.isHidden {
            userFlow.setZoom(transform(userFlow.zoom))
        } else {
            canvas.setZoom(transform(canvas.zoom))
        }
    }
    @objc func zoomOut() { applyZoom { $0 / 1.18 } }
    @objc func zoomIn() { applyZoom { $0 * 1.18 } }
    @objc func fit() {
        if !forceGraph.isHidden {
            forceGraph.fitAll()
        } else if !memoryGraph.isHidden {
            memoryGraph.fitAll()
        } else if !flowTree.isHidden {
            flowTree.fitAll()
        } else if !userFlow.isHidden {
            userFlow.fitAll()
        } else {
            canvas.fitAll()
        }
        updateZoomTitle()
    }
    @objc private func resetZoom() { applyZoom { _ in 1 } }
}

// MARK: - Workspace: side panels, command palette, detail card and graph options

extension GraphStudioViewController {
    fileprivate func installWorkspaceOverlays() {
        panelTargets = [preferences.bool(forKey: Self.navigationVisibleKey), preferences.bool(forKey: Self.detailsVisibleKey)]
        panelProgress = panelTargets.map { $0 ? 1 : 0 }
        splitView.subviews[0].isHidden = !panelTargets[0]
        splitView.subviews[2].isHidden = !panelTargets[1]

        ruleHUD.isHidden = true
        ruleHUD.translatesAutoresizingMaskIntoConstraints = false
        ruleHUD.provider = { [weak self] in self?.ruleHUDSnapshot() ?? RuleHUDSnapshot(rules: [:], tickDuration: 0, drawDuration: 0,
                                                                                       framesPerSecond: 0, visibleNodes: 0, visibleEdges: 0, engines: []) }
        ruleHUD.onReset = { [weak self] in
            self?.graphState.ruleCounter.reset()
            self?.forceGraph.model.ruleCounter.reset()
        }
        view.addSubview(ruleHUD)
        let graphPanel = splitView.subviews[1]
        NSLayoutConstraint.activate([
            ruleHUD.trailingAnchor.constraint(equalTo: graphPanel.trailingAnchor, constant: -14),
            ruleHUD.topAnchor.constraint(equalTo: graphPanel.topAnchor, constant: 14),
        ])

        // The canvas outlines each module in the colors of the Groups view and the module tags.
        canvas.moduleColor = { [weak self] module in self?.forceGraph.color(forModule: module) ?? StudioTheme.neutralNode }

        detailCard.isHidden = true
        detailCard.onClose = { [weak self] in self?.dismissDetailCard() }
        // Fit keeps the graphs clear of the docked card while it shows.
        detailCard.onVisibilityChanged = { [weak self] visible in
            let inset = visible ? NodeDetailCard.width + NodeDetailCardPlacement.margin * 2 : 0
            self?.forceGraph.trailingInset = inset
            self?.memoryGraph.trailingInset = inset
            self?.flowTree.trailingInset = inset
            self?.userFlow.trailingInset = inset
            self?.placeBottomBar()
        }
        view.addSubview(detailCard)
        // The card is as tall as the graph: follow the graph surfaces when the window or the panels resize them.
        for surface in [forceGraph, memoryGraph, flowTree, userFlow, canvas] as [NSView] {
            surface.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: surface,
                                                   queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.placeDetailCard() }
            }
        }

        commandPalette.isHidden = true
        commandPalette.translatesAutoresizingMaskIntoConstraints = false
        commandPalette.provider = { [weak self] query in self?.paletteItems(for: query) ?? [] }
        commandPalette.onClose = { [weak self] in self?.restoreSurfaceFocus() }
        view.addSubview(commandPalette)
        NSLayoutConstraint.activate([
            commandPalette.leadingAnchor.constraint(equalTo: splitView.leadingAnchor),
            commandPalette.trailingAnchor.constraint(equalTo: splitView.trailingAnchor),
            commandPalette.topAnchor.constraint(equalTo: splitView.topAnchor),
            commandPalette.bottomAnchor.constraint(equalTo: splitView.bottomAnchor),
        ])

        graphOptionsButton.target = self
        graphOptionsButton.action = #selector(showGraphOptions(_:))
        graphOptionsButton.toolTip = "Graph filters and settings"
        graphOptionsButton.setAccessibilityLabel("Graph filters and settings")
        forceGraph.onOptionsChanged = { [weak self] in
            guard let self, self.graphOptions.isViewLoaded else { return }
            self.graphOptions.refresh()
        }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        guard escapeMonitor == nil else { return }
        // The graph views do not all handle Escape themselves, so the window-level key stream closes the card.
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return event }
            let window = event.window.map(ObjectIdentifier.init)
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, let own = self.view.window, ObjectIdentifier(own) == window, self.isDetailCardVisible,
                      !self.isCommandPaletteVisible, !(own.firstResponder is NSTextView) else { return false }
                self.dismissDetailCard()
                return true
            }
            return handled ? nil : event
        }
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        escapeMonitor = nil
    }

    // MARK: Side panels

    @objc func toggleNavigation(_ sender: Any?) { setNavigationVisible(!isNavigationVisible) }
    @objc func toggleDetails(_ sender: Any?) { setDetailsVisible(!isDetailsVisible) }

    func setNavigationVisible(_ visible: Bool, animated: Bool = true, persist: Bool = true) {
        setPanel(0, visible: visible, animated: animated, persist: persist)
    }

    func setDetailsVisible(_ visible: Bool, animated: Bool = true, persist: Bool = true) {
        setPanel(1, visible: visible, animated: animated, persist: persist)
    }

    private func setPanel(_ index: Int, visible: Bool, animated: Bool, persist: Bool) {
        if persist { preferences.set(visible, forKey: index == 0 ? Self.navigationVisibleKey : Self.detailsVisibleKey) }
        guard panelTargets[index] != visible else { return }
        panelTargets[index] = visible
        if index == 1 { updateDetailCard() }
        guard animated, view.window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            finishPanelAnimations()
            return
        }
        panelFrom = panelProgress
        panelAnimationStart = CACurrentMediaTime()
        layoutSplit()
        if panelTimer == nil {
            let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.stepPanelAnimation() }
            }
            RunLoop.main.add(timer, forMode: .common)
            panelTimer = timer
        }
    }

    private func stepPanelAnimation() {
        let t = min(1, (CACurrentMediaTime() - panelAnimationStart) / Self.panelAnimationDuration)
        let eased = CGFloat(1 - pow(1 - t, 3))
        for index in 0..<2 {
            let target: CGFloat = panelTargets[index] ? 1 : 0
            panelProgress[index] = panelFrom[index] + (target - panelFrom[index]) * eased
        }
        layoutSplit()
        placeDetailCard()
        if t >= 1 { finishPanelAnimations() }
    }

    /// Ends any running slide, leaving the panels where they are headed.
    func finishPanelAnimations() {
        panelTimer?.invalidate()
        panelTimer = nil
        panelProgress = panelTargets.map { $0 ? 1 : 0 }
        layoutSplit()
        view.layoutSubtreeIfNeeded()
        // Repaint the whole split view: a divider drawn mid-slide must not stay in the canvas.
        splitView.setNeedsDisplay(splitView.bounds)
        splitView.subviews[1].setNeedsDisplay(splitView.subviews[1].bounds)
        placeDetailCard()
    }

    // MARK: Rule HUD

    @objc func toggleRuleHUD(_ sender: Any?) {
        ruleHUD.isHidden.toggle()
    }

    fileprivate func ruleHUDSnapshot() -> RuleHUDSnapshot {
        let explorer = graphState.graph
        let force = forceGraph.model.graph
        func engine(_ name: String, _ graph: AtomicGraph.Graph) -> RuleHUDSnapshot.Engine {
            RuleHUDSnapshot.Engine(name: name, nodes: graph.counter(for: .nodes), edges: graph.counter(for: .edges),
                                   updates: graph.counter(for: .updates), invalidations: graph.counter(for: .invalidations),
                                   changes: graph.counter(for: .changes), transactions: graph.counter(for: .transactions))
        }
        return RuleHUDSnapshot(rules: ruleEvaluations, tickDuration: forceGraph.averageTickDuration,
                               drawDuration: forceGraph.averageDrawDuration, framesPerSecond: forceGraph.framesPerSecond,
                               visibleNodes: forceGraph.topology.ids.count, visibleEdges: forceGraph.topology.links.count,
                               engines: explorer === force
                                   ? [engine("shared AG", explorer)]
                                   : [engine("explorer AG", explorer), engine("force AG", force)])
    }

    // MARK: Command palette

    @objc func showCommandPalette(_ sender: Any? = nil) {
        if graphOptionsPopover.isShown { graphOptionsPopover.performClose(nil) }
        commandPalette.present()
    }

    private func paletteItems(for query: String) -> [CommandPaletteItem] {
        CommandPaletteSearch.results(query: query, nodes: canvas.nodes, actions: paletteActions(),
                                     color: { [weak self] node in self?.forceGraph.color(forModule: node.moduleName, override: node.colorOverride) },
                                     selectNode: { [weak self] id in self?.revealNode(id) })
    }

    /// Selects a node, centers it in the current view and gives the keyboard back to the graph.
    func revealNode(_ id: String) {
        // Selecting and focusing each select the node; the inspector and the card are built once, at the end, from
        // the state they would have been left showing.
        inspectorDeferrals += 1
        selectFromForceGraph(id)
        focusNode(id)
        if viewMode == .memory { memoryGraph.focus(id) }
        inspectorDeferrals -= 1
        detailCardDismissedID = nil
        if inspectorIsDue {
            inspectorIsDue = false
            showInspector()
        } else {
            updateDetailCard()
        }
        restoreSurfaceFocus()
    }

    private func paletteActions() -> [CommandPaletteAction] {
        var actions: [CommandPaletteAction] = []
        for mode in StudioViewMode.offered {
            actions.append(CommandPaletteAction(id: "view.\(mode)", title: "Show \(mode.title) View", subtitle: "View",
                                                symbol: mode.symbol, keywords: [mode.help]) { [weak self] in self?.setViewMode(mode) })
        }
        let filters = forceGraph.model.filters
        for item in GraphOptionsViewController.filterItems {
            let isOn = filters[keyPath: item.key]
            let key = item.key
            actions.append(CommandPaletteAction(id: "toggle.\(item.title.lowercased())", title: "\(isOn ? "Hide" : "Show") \(item.title)",
                                                subtitle: "Filter", symbol: isOn ? "eye.slash" : "eye", keywords: ["toggle", "filter"]) {
                [weak self] in self?.forceGraph.setFilter(key, to: !isOn)
            })
        }
        actions.append(CommandPaletteAction(id: "panel.navigation", title: "\(isNavigationVisible ? "Hide" : "Show") Navigation",
                                            subtitle: "Panel  ⌘0", symbol: "sidebar.left", keywords: ["sidebar", "explorer", "modules"]) {
            [weak self] in self?.toggleNavigation(nil)
        })
        actions.append(CommandPaletteAction(id: "panel.details", title: "\(isDetailsVisible ? "Hide" : "Show") Details",
                                            subtitle: "Panel  ⌥⌘0", symbol: "sidebar.right", keywords: ["inspector"]) {
            [weak self] in self?.toggleDetails(nil)
        })
        actions.append(CommandPaletteAction(id: "panel.options", title: "Graph Filters and Settings…", subtitle: "Panel",
                                            symbol: "slider.horizontal.3", keywords: ["forces", "physics", "groups", "options"]) {
            [weak self] in self?.showGraphOptions(nil)
        })
        actions.append(CommandPaletteAction(id: "panel.rules", title: "\(isRuleHUDVisible ? "Hide" : "Show") AtomicGraph Stats",
                                            subtitle: "Debug  ⌥⌘D", symbol: "gauge.with.dots.needle.33percent",
                                            keywords: ["hud", "debug", "atomicgraph", "stats", "performance", "recompute"]) {
            [weak self] in self?.toggleRuleHUD(nil)
        })
        actions.append(CommandPaletteAction(id: "graph.fit", title: "Fit Graph", subtitle: "Zoom", symbol: "arrow.up.left.and.arrow.down.right",
                                            keywords: ["zoom"]) { [weak self] in self?.fit() })
        actions.append(CommandPaletteAction(id: "project.open", title: "Open Map…", subtitle: "Project", symbol: "folder",
                                            keywords: ["file", "json"]) { [weak self] in self?.openProjectMap() })
        actions.append(CommandPaletteAction(id: "project.generate", title: "Map Swift Code…", subtitle: "Project", symbol: "swift",
                                            keywords: ["generate", "analyze", "project"]) { [weak self] in self?.generateProjectMap() })
        if projectDisplay != nil {
            actions.append(CommandPaletteAction(id: "project.files", title: "All Map Files", subtitle: "Project", symbol: "folder",
                                                keywords: ["files", "sources"]) { [weak self] in self?.showProjectFiles() })
        }
        if onShowWelcome != nil {
            actions.append(CommandPaletteAction(id: "project.welcome", title: "Welcome", subtitle: "Project", symbol: "bolt",
                                                keywords: ["start", "recent", "home"]) { [weak self] in self?.showWelcome() })
        }
        return actions
    }

    /// The surface the center panel shows.
    private var visibleSurface: NSView {
        !forceGraph.isHidden ? forceGraph : (!memoryGraph.isHidden ? memoryGraph
            : (!flowTree.isHidden ? flowTree : (!userFlow.isHidden ? userFlow : canvas)))
    }

    private func restoreSurfaceFocus() {
        let surface: NSView = visibleSurface === flowTree ? flowTree.focusView
            : (visibleSurface === userFlow ? userFlow.documentView : visibleSurface)
        view.window?.makeFirstResponder(surface)
    }

    // MARK: Detail card

    override func cancelOperation(_ sender: Any?) {
        if isCommandPaletteVisible {
            commandPalette.close()
        } else if isDetailCardVisible {
            dismissDetailCard()
        }
    }

    private func dismissDetailCard() {
        detailCardDismissedID = detailCardKey
        detailCard.isHidden = true
    }

    /// What the card shows: a row of the Tree view, or a node.
    private var detailCardKey: String? { inspectedRowID.map { "row:" + $0 } ?? inspectedNodeID }

    /// Fills the floating card with the inspector's content when a node or a Tree row is selected and the details panel
    /// is closed.
    fileprivate func updateDetailCard() {
        let key = detailCardKey
        guard key != nil, !isDetailsVisible, detailCardDismissedID != key else {
            if key == nil || key != detailCardDismissedID { detailCardDismissedID = nil }
            detailCard.isHidden = true
            return
        }
        let text = inspectorText
        inspectorTarget = detailCard.stack
        buildInspector()
        inspectorTarget = nil
        inspectorText = text
        detailCard.isHidden = false
        placeDetailCard()
    }

    /// Docks the card to the top trailing corner of the visible graph, as tall as the graph area.
    fileprivate func placeDetailCard() {
        guard !detailCard.isHidden else { return }
        let surface = visibleSurface
        let area = surface.convert(surface.bounds, to: view)
        let frame = NodeDetailCardPlacement.docked(width: NodeDetailCard.width, in: area, flipped: view.isFlipped)
        // Called on every animation frame: touch the frame only when it changes.
        if detailCard.frame != frame { detailCard.frame = frame }
    }

    // MARK: Graph options

    @objc func showGraphOptions(_ sender: Any?) {
        if graphOptionsPopover.isShown {
            graphOptionsPopover.performClose(sender)
            return
        }
        if graphOptionsButton.window != nil {
            graphOptionsPopover.show(relativeTo: graphOptionsButton.bounds, of: graphOptionsButton, preferredEdge: .minY)
        } else if forceGraph.window != nil {
            let anchor = NSRect(x: forceGraph.bounds.maxX - 40, y: forceGraph.bounds.maxY - 10, width: 20, height: 10)
            graphOptionsPopover.show(relativeTo: anchor, of: forceGraph, preferredEdge: .minY)
        }
    }
}

// MARK: - Tree details: the selected row of the Tree view

extension GraphStudioViewController {
    /// A row of the Tree view was selected: it selects its function, if it stands for one, and the details describe
    /// the row. The details are built once, after the selection.
    fileprivate func treeRowSelected(_ row: FlowTreeRow) {
        inspectorDeferrals += 1
        if let node = row.nodeID {
            selectingFromTree = true
            selectFromForceGraph(node)
            selectingFromTree = false
        }
        inspectorDeferrals -= 1
        inspectorIsDue = false
        treeRowSelection = (row.id, canvas.selectedNodeID)
        showInspector()
    }

    /// The Tree view's selected row, when the details describe it: in Tree mode, while the row is the latest selection.
    /// A row that stands for a function needs that function to be the selection; a condition, a branch or a call
    /// outside the project needs the selection it was chosen with.
    fileprivate func inspectedTreeRow() -> FlowTreeRow? {
        guard viewMode == .tree, let id = flowTree.treeView.selectedRowID,
              let row = flowTree.model.rows.first(where: { $0.id == id }) else { return nil }
        if let node = row.nodeID {
            return node == canvas.selectedNodeID || canvas.node(for: node) == nil ? row : nil
        }
        guard let chosen = treeRowSelection, chosen.rowID == id, chosen.nodeID == canvas.selectedNodeID else { return nil }
        return row
    }

    private static func treeKindName(_ kind: FlowTreeRow.Kind) -> String {
        switch kind {
        case .trigger: "Trigger"
        case .condition: "Condition"
        case .branch: "Branch"
        case .action: "Action"
        case .candidate: "Possible target"
        case .recursion: "Recursion"
        }
    }

    /// Describes a row of the Tree view: what it is, where it is written, and what it leads to.
    fileprivate func buildTreeInspector(_ row: FlowTreeRow) {
        let model = flowTree.model
        inspectedNodeID = row.nodeID
        inspectedRowID = "\(model.rootID ?? "")|\(row.id)"
        clear(inspectorStack)
        inspectorText = ""
        addInspectorSection(Self.treeKindName(row.kind).uppercased() + " DETAILS")
        switch row.kind {
        case .trigger:
            guard let id = row.nodeID else { return }
            addTreeHeader(model.qualifiedTitle(of: id), module: row.module, kind: .trigger, identifier: id)
            addTreeSection("TRIGGER")
            if let category = model.category(of: id) {
                addTreeText(category.title, font: .systemFont(ofSize: 12, weight: .semibold))
                addTreeText(category.summary, color: StudioTheme.textSecondary)
            } else {
                addTreeText("The root of the tree: the flow starts here, though calls in the project reach it too.",
                            color: StudioTheme.textSecondary)
            }
            addTreeSection("FLOW")
            let counts = model.flowCounts(of: id)
            addTreeText("\(Self.counted(counts.conditions, "condition")), \(Self.counted(counts.actions, "action")) in its body")
            let reach = model.reach(of: id)
            addTreeText(reach.functions == 0 ? "Reaches no other function in the project."
                            : "Reaches \(Self.counted(reach.functions, "function")) in \(Self.counted(reach.modules.count, "module")): "
                            + reach.modules.joined(separator: ", "),
                        color: StudioTheme.textSecondary)
            addTreeFunctionDetails(id, showAsRoot: false)
        case .condition:
            guard case let .condition(detail)? = model.detail(of: row.id) else { return addTreeText(row.title) }
            let condition = detail.condition
            addTreeHeader(row.title, module: model.module(of: detail.function), kind: .condition,
                          identifier: treeLocation(detail.function, line: condition.line))
            addTreeSection("CONDITION")
            addTreeText(condition.text.isEmpty ? condition.kind.rawValue : condition.text, font: .monospacedSystemFont(ofSize: 12, weight: .semibold))
            addTreeText("Kind: \(condition.kindTitle)", color: StudioTheme.textSecondary)
            addTreeText("Line \(condition.line) in \(model.qualifiedTitle(of: detail.function))", color: StudioTheme.textSecondary)
            addTreeSection("BRANCHES · \(detail.branches.count)")
            if detail.branches.isEmpty { addTreeText("None.", color: StudioTheme.textTertiary) }
            for branch in detail.branches {
                addTreeText(branch.title, font: .monospacedSystemFont(ofSize: 11.5, weight: .semibold))
                addTreeText("\(branch.meaning) · \(Self.counted(branch.actions, "action"))", color: StudioTheme.textSecondary)
            }
            addTreeSection("CALLS IN THE CONDITION · \(detail.testCalls.count)")
            addTreeCalls(detail.testCalls, empty: "None.")
        case .branch:
            guard case let .branch(detail)? = model.detail(of: row.id) else { return addTreeText(row.title) }
            let condition = detail.condition
            addTreeHeader(detail.title, module: model.module(of: detail.function), kind: .branch,
                          identifier: treeLocation(detail.function, line: condition.line))
            addTreeSection("BRANCH")
            addTreeText(detail.meaning, font: .systemFont(ofSize: 12, weight: .semibold))
            let title = condition.text.isEmpty ? condition.kind.rawValue : "\(condition.kind.rawValue) \(condition.text)"
            addTreeText("Of \(title) at line \(condition.line) in \(model.qualifiedTitle(of: detail.function))", color: StudioTheme.textSecondary)
            addTreeSection("ACTIONS · \(detail.calls.count)")
            addTreeCalls(detail.calls, empty: "No calls in this branch.")
        case .action:
            guard case let .action(detail)? = model.detail(of: row.id) else { return addTreeText(row.title) }
            let targets = detail.call.targets.filter { model.title(of: $0) != nil }
            let place = "Called at line \(detail.call.line) in \(model.qualifiedTitle(of: detail.function))"
            if let target = row.nodeID {
                addTreeHeader(model.qualifiedTitle(of: target), module: row.module, kind: .action, identifier: target)
                addTreeSection("CALL")
                addTreeText(place, color: StudioTheme.textSecondary)
                addTreeFunctionDetails(target, showAsRoot: true)
            } else {
                addTreeHeader(detail.call.name, module: nil, kind: .action, identifier: treeLocation(detail.function, line: detail.call.line))
                addTreeSection("CALL")
                addTreeText(place, color: StudioTheme.textSecondary)
                if targets.count > 1 {
                    addTreeSection("POSSIBLE TARGETS · \(targets.count)")
                    addTreeText("The call is ambiguous: it may reach any of these.", color: StudioTheme.textTertiary)
                    for target in targets {
                        let line = projectDisplay?.nodesByID[target]?.line.map { "  ·  L\($0)" } ?? ""
                        addTreeText("\(model.qualifiedTitle(of: target))  ·  \(model.module(of: target) ?? "Root")\(line)",
                                    font: .monospacedSystemFont(ofSize: 11.5, weight: .regular))
                    }
                } else {
                    addTreeText("Calls something outside the project, or a call that could not be resolved.", color: StudioTheme.textTertiary)
                }
            }
        case .candidate:
            guard let id = row.nodeID else { return }
            addTreeHeader(model.qualifiedTitle(of: id), module: row.module, kind: .candidate, identifier: id)
            addTreeSection("POSSIBLE TARGET")
            addTreeText("One of the functions an ambiguous call may reach.", color: StudioTheme.textSecondary)
            addTreeFunctionDetails(id, showAsRoot: true)
        case .recursion:
            guard let id = row.nodeID else { return }
            addTreeHeader(model.qualifiedTitle(of: id), module: row.module, kind: .recursion, identifier: id)
            addTreeSection("RECURSION")
            addTreeText("Calls back into \(model.qualifiedTitle(of: id)), already open above: the tree stops here.")
            if case let .action(detail)? = model.detail(of: row.id) {
                addTreeText("Line \(detail.call.line) in \(model.qualifiedTitle(of: detail.function))", color: StudioTheme.textSecondary)
            }
        }
    }

    /// `path:line` of a line in a function's file.
    private func treeLocation(_ function: String, line: Int) -> String {
        guard let path = projectDisplay?.nodesByID[function]?.path, !path.isEmpty else { return "L\(line)" }
        return "\(path):\(line)"
    }

    private func addTreeHeader(_ title: String, module: String?, kind: FlowTreeRow.Kind, identifier: String) {
        let style = FlowTreeDocumentView.style(for: kind)
        let color = module.map { forceGraph.color(forModule: $0) } ?? style.color
        let header = InspectorHeaderView(title: title, module: module ?? "—", kind: Self.treeKindName(kind), color: color,
                                         symbol: style.symbol, identifier: identifier)
        inspectorStack.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: inspectorStack.widthAnchor).isActive = true
        inspectorText += [title, module ?? "", Self.treeKindName(kind)].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private func addTreeSection(_ title: String) {
        addInspectorSection(title)
        inspectorText += "\n" + title
    }

    private func addTreeText(_ text: String, font: NSFont = .systemFont(ofSize: 12), color: NSColor = StudioTheme.textPrimary) {
        addInspectorText(text, font: font, color: color)
        inspectorText += "\n" + text
    }

    /// One line per call: its line, its name and where it leads.
    private func addTreeCalls(_ calls: [FunctionFlow.Action], empty: String) {
        if calls.isEmpty { addTreeText(empty, color: StudioTheme.textTertiary) }
        let model = flowTree.model
        for call in calls {
            let targets = call.targets.filter { model.title(of: $0) != nil }
            let leads = targets.count == 1 ? " → \(model.qualifiedTitle(of: targets[0]))"
                : (targets.isEmpty ? "  (outside the project)" : " → \(targets.count) possible targets")
            addTreeText("L\(call.line)  \(call.name)\(leads)", font: .monospacedSystemFont(ofSize: 11.5, weight: .regular))
        }
    }

    /// What a row that stands for a function adds: Open in Xcode and Show as root, the signature, the documentation,
    /// the source, and, in an editable map, the appearance and the node actions, as in the node details.
    private func addTreeFunctionDetails(_ id: String, showAsRoot: Bool) {
        guard let node = projectDisplay?.nodesByID[id] else { return }
        if canOpenInXcode(node) {
            addInspectorAction("Open in Xcode", symbol: "hammer", action: #selector(openSelectionInXcode))
        }
        if showAsRoot {
            addInspectorAction("Show as root", symbol: "arrow.up.to.line", action: #selector(showInspectedAsRoot))
        }
        addTreeSection("SIGNATURE")
        addTreeText(node.inputs.isEmpty ? "Inputs: none" : "Inputs:\n" + node.inputs.joined(separator: "\n"))
        addTreeText("Output: \(node.output ?? "Not specified")")
        addTreeSection("DOCUMENTATION")
        let documentation = node.documentation ?? "No documentation provided."
        addDocumentationCard(documentation)
        inspectorText += "\n" + documentation
        if !node.path.isEmpty {
            addTreeSection("SOURCE")
            addTreeText(node.line.map { "\(node.path):\($0)" } ?? node.path, font: .monospacedSystemFont(ofSize: 11, weight: .regular),
                        color: StudioTheme.textTertiary)
        }
        if document != nil {
            addAppearanceControls(node)
            addInspectorSection("ACTIONS")
            addInspectorAction("Edit Node…", symbol: "square.and.pencil", action: #selector(editNodeAction))
            addInspectorAction("Add Connection…", symbol: "link", action: #selector(addConnectionAction))
            addInspectorAction("Edit Connection…", symbol: "pencil", action: #selector(editConnectionAction))
            addInspectorAction("Delete Connection…", symbol: "link.badge.minus", action: #selector(deleteConnectionAction))
            addInspectorAction("Delete Node…", symbol: "trash", action: #selector(deleteNodeAction), destructive: true)
        }
    }

    /// Roots the tree at the function the details describe.
    @objc fileprivate func showInspectedAsRoot() {
        guard let id = inspectedNodeID else { return }
        if flowTree.model.rootID == id {
            flowTree.treeView.selectRow("root")
        } else {
            flowTree.focus(id)
        }
    }
}

// MARK: - Flow details: the selected screen or event of the Flow view

extension GraphStudioViewController {
    /// The screen, event or step of the Flow view the details describe: in Flow mode, the selection, when the flow
    /// shows it.
    fileprivate func inspectedFlowItem() -> String? {
        guard viewMode == .flow, let id = userFlow.documentView.selectedID ?? canvas.selectedNodeID else { return nil }
        let flow = userFlow.flow
        return flow.screen(id) != nil || flow.event(id) != nil || flow.step(id) != nil ? id : nil
    }

    /// The tabs of the Flow details: what it is, its triggers (an event's own trigger) and its planned actions.
    enum FlowDetailsTab: String, CaseIterable {
        case info, triggers, actions
    }

    /// Describes a screen or an event in tabs; a step is described by its event's details, with the step singled out
    /// among the actions.
    fileprivate func buildFlowInspector(_ id: String) {
        let flow = userFlow.flow
        let step = flow.step(id)
        let eventID = step?.event ?? id
        if let step, step.id != inspectedFlowStep { flowDetailsTab = step.isPlanned ? .actions : .info }
        inspectedFlowStep = step?.id
        inspectedNodeID = eventID
        inspectedRowID = "flow|\(id)"
        clear(inspectorStack)
        inspectorText = ""
        if let screen = flow.screen(id) {
            addTreeSection(screen.isPlanned ? "PLANNED SCREEN" : "SCREEN DETAILS")
            addFlowHeader(screen.name, module: screen.module ?? (screen.isPlanned ? "Planned" : nil),
                          kind: screen.isPlanned ? "Planned screen" : "Screen", symbol: "rectangle.portrait", node: screen.id)
            let actions = screen.events.reduce(0) { $0 + Self.plannedActionCount($1) }
            addFlowTabs(["Info", "Triggers · \(screen.events.count)", "Actions · \(actions)"]) { tab in
                switch tab {
                case .info: buildScreenInfo(screen, in: flow)
                case .triggers: buildScreenTriggers(screen)
                case .actions: buildScreenActions(screen, in: flow)
                }
            }
        } else if let screen = flow.screens.first(where: { $0.events.contains { $0.id == eventID } }),
                  let event = screen.events.first(where: { $0.id == eventID }) {
            addTreeSection(event.isPlanned ? "PLANNED EVENT" : "EVENT DETAILS")
            addFlowHeader(event.title, module: screen.module ?? (screen.isPlanned ? "Planned" : nil),
                          kind: (event.isPlanned ? "Planned event · " : "UI event · ") + event.kind, symbol: "hand.tap", node: event.id)
            addFlowTabs(["Info", "Trigger", "Actions · \(Self.plannedActionCount(event))"]) { tab in
                switch tab {
                case .info: buildEventInfo(event, on: screen, in: flow)
                case .triggers: buildEventTrigger(event)
                case .actions: buildEventActions(event, in: flow)
                }
            }
        }
    }

    /// The planned steps of an event, not counting Else rows.
    private static func plannedActionCount(_ event: UserFlow.Event) -> Int {
        event.steps.filter { !$0.isBranch }.count
    }

    /// The tab bar, then a stack per tab built by `build` with the details' helpers; only the current tab shows.
    private func addFlowTabs(_ titles: [String], build: (FlowDetailsTab) -> Void) {
        let host = inspectorStack
        let bar = FlowSegmentedBar()
        bar.identifier = NSUserInterfaceItemIdentifier("flow.tabs")
        for (tab, title) in zip(FlowDetailsTab.allCases, titles) {
            bar.addSegment(title, identifier: "flow.tabButton.\(tab.rawValue)", target: self, action: #selector(flowDetailsTabClicked(_:)))
        }
        host.addArrangedSubview(bar)
        bar.widthAnchor.constraint(equalTo: host.widthAnchor).isActive = true
        bar.heightAnchor.constraint(equalToConstant: 32).isActive = true
        host.setCustomSpacing(12, after: bar)
        let previous = inspectorTarget
        for tab in FlowDetailsTab.allCases {
            let container = NSStackView()
            container.orientation = .vertical
            container.alignment = .leading
            container.spacing = host.spacing
            container.identifier = NSUserInterfaceItemIdentifier("flow.tab.\(tab.rawValue)")
            host.addArrangedSubview(container)
            container.widthAnchor.constraint(equalTo: host.widthAnchor).isActive = true
            inspectorTarget = container
            build(tab)
            inspectorTarget = previous
        }
        showFlowDetailsTab(in: host)
    }

    /// Shows the current tab's stack in `host` and marks its button.
    private func showFlowDetailsTab(in host: NSView, animated: Bool = false) {
        for view in host.subviews {
            guard let raw = view.identifier?.rawValue else { continue }
            if raw.hasPrefix("flow.tab.") {
                view.isHidden = raw != "flow.tab.\(flowDetailsTab.rawValue)"
            } else if let bar = view as? FlowSegmentedBar {
                bar.select(FlowDetailsTab.allCases.firstIndex(of: flowDetailsTab) ?? 0, animated: animated)
            }
        }
    }

    @objc private func flowDetailsTabClicked(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, raw.hasPrefix("flow.tabButton."),
              let tab = FlowDetailsTab(rawValue: String(raw.dropFirst("flow.tabButton.".count))) else { return }
        selectFlowDetailsTab(tab, animated: true)
    }

    /// Shows a tab of the Flow details, in the panel and the floating card.
    func selectFlowDetailsTab(_ tab: FlowDetailsTab, animated: Bool = false) {
        flowDetailsTab = tab
        for stack in [inspectorPanelStack, detailCard.stack] { showFlowDetailsTab(in: stack, animated: animated) }
    }

    /// The segmented picker of the Flow details' tabs: for tests.
    var flowDetailsTabBar: FlowSegmentedBar? {
        inspectorControl("flow.tabs", in: isDetailsVisible ? inspectorPanelStack : detailCard.stack) as? FlowSegmentedBar
    }

    /// The stack of a tab of the Flow details: for tests.
    func flowDetailsTabView(_ tab: FlowDetailsTab) -> NSView? {
        inspectorControl("flow.tab.\(tab.rawValue)", in: isDetailsVisible ? inspectorPanelStack : detailCard.stack)
    }

    /// The titles of the Flow details' tabs, in order: for tests.
    var flowDetailsTabTitles: [String] {
        guard let bar = inspectorControl("flow.tabs", in: isDetailsVisible ? inspectorPanelStack : detailCard.stack) else { return [] }
        return bar.subviews.compactMap { ($0 as? NSButton)?.title }
    }

    /// What a group of events is for, in the order the details list them.
    private enum FlowEventGroup: String, CaseIterable {
        case navigation = "Navigation", actions = "Actions", lifecycle = "Lifecycle", changes = "Changes"

        init(_ kind: String) {
            if SwiftDeclaration.navigationEvents.contains(kind) {
                self = .navigation
            } else if ["onAppear", "onDisappear", "task"].contains(kind) {
                self = .lifecycle
            } else if ["onChange", "onReceive", "onOpenURL", "refreshable"].contains(kind) {
                self = .changes
            } else {
                self = .actions
            }
        }
    }

    /// One sentence on when an event runs.
    nonisolated static func flowEventSummary(_ kind: String) -> String {
        switch kind {
        case "Button": "Runs when the user taps it."
        case "onTapGesture": "Runs when the user taps the view."
        case "onLongPressGesture": "Runs when the user presses and holds the view."
        case "onDrag": "Runs with dragX and dragY displacement in points."
        case "onScroll": "Runs with scrollX and scrollY displacement in points."
        case "onTimer": "Runs on the configured interval with a one-based timerTick."
        case "onAppear": "Runs when the view appears."
        case "onDisappear": "Runs when the view disappears."
        case "task": "Runs as an async task when the view appears; cancelled when it disappears."
        case "refreshable": "Runs when the user pulls to refresh."
        case "onSubmit", "onCommit": "Runs when the user submits the field."
        case "onChange": "Runs when the value it watches changes."
        case "onReceive": "Runs when its publisher sends a value."
        case "onOpenURL": "Runs when the app is asked to open a URL."
        case "onHover": "Runs when the pointer enters or leaves the view."
        case "onDelete": "Runs when the user deletes rows."
        case "onMove": "Runs when the user moves rows."
        case "NavigationLink": "Shows its destination when the user taps the link."
        case "sheet": "Shows its content as a sheet while its condition holds."
        case "fullScreenCover": "Shows its content over the whole screen while its condition holds."
        case "popover": "Shows its content in a popover while its condition holds."
        case "navigationDestination": "Builds the screen for a value pushed on the navigation stack."
        case "IBAction": "Runs when the control it is connected to sends its action."
        default: "Runs on a UI event."
        }
    }

    private func addFlowHeader(_ title: String, module: String?, kind: String, symbol: String, node id: String) {
        let node = projectDisplay?.nodesByID[id]
        let location = node.map { node in node.line.map { "\(node.path):\($0)" } ?? node.path } ?? id
        let color = module.map { forceGraph.color(forModule: $0) } ?? StudioTheme.accent
        let header = InspectorHeaderView(title: title, module: module ?? "—", kind: kind, color: color, symbol: symbol, identifier: location)
        inspectorStack.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: inspectorStack.widthAnchor).isActive = true
        inspectorText += [title, module ?? "", kind].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// A button per screen, which selects it in the flow.
    private func addFlowScreenButtons(_ ids: [String], in flow: UserFlow) {
        var seen = Set<String>()
        for id in ids where seen.insert(id).inserted {
            guard let screen = flow.screen(id) else { continue }
            let button = addInspectorAction(screen.name, symbol: "rectangle.portrait", action: #selector(showFlowScreen(_:)))
            button.identifier = NSUserInterfaceItemIdentifier(id)
            button.toolTip = "Select \(screen.name) in the flow"
        }
    }

    /// Open in Xcode, the documentation and the source of the node the details describe.
    private func addFlowSource(_ id: String) {
        guard let node = projectDisplay?.nodesByID[id] else { return }
        if canOpenInXcode(node) {
            addInspectorAction("Open in Xcode", symbol: "hammer", action: #selector(openSelectionInXcode))
        }
        if let documentation = node.documentation {
            addTreeSection("DOCUMENTATION")
            addDocumentationCard(documentation)
            inspectorText += "\n" + documentation
        }
        if !node.path.isEmpty {
            addTreeSection("SOURCE")
            addTreeText(node.line.map { "\(node.path):\($0)" } ?? node.path, font: .monospacedSystemFont(ofSize: 11, weight: .regular),
                        color: StudioTheme.textTertiary)
        }
    }

    private func buildScreenInfo(_ screen: UserFlow.Screen, in flow: UserFlow) {
        if screen.isPlanned { addFlowNameField(screen.name) }
        let leaving = flow.transitions.filter { $0.from == screen.id }
        let arriving = flow.transitions.filter { $0.to == screen.id }
        let stats = InspectorStatsView([("\(screen.events.count)", "Events"), ("\(leaving.count)", "Leads to"),
                                        ("\(arriving.count)", "Reached from")])
        inspectorStack.addArrangedSubview(stats)
        stats.widthAnchor.constraint(equalTo: inspectorStack.widthAnchor).isActive = true
        let launches = flow.launches.filter { $0.to == screen.id }
        let isStart = flow.startScreen == screen.id
        if !launches.isEmpty || isStart {
            addTreeSection("APP START")
            if isStart {
                addTreeText("Start screen: the design chooses it as where the app starts.", font: .systemFont(ofSize: 12, weight: .semibold))
            }
            for launch in launches {
                addTreeText("The app can start here.", font: .systemFont(ofSize: 12, weight: .semibold))
                addTreeText(([launch.entry] + launch.via + [screen.name]).joined(separator: " → "),
                            font: .monospacedSystemFont(ofSize: 11.5, weight: .regular), color: StudioTheme.textSecondary)
            }
        }
        addTreeSection("LEADS TO · \(leaving.count)")
        if leaving.isEmpty { addTreeText("No event of this screen leads to another.", color: StudioTheme.textTertiary) }
        for transition in leaving {
            let event = flow.event(transition.event)?.title ?? "?"
            addTreeText("\(event) → \(flow.screen(transition.to)?.name ?? "?")", font: .monospacedSystemFont(ofSize: 11.5, weight: .medium))
            addTreeText(Self.flowRoute(transition), color: StudioTheme.textSecondary)
        }
        addFlowScreenButtons(leaving.map(\.to), in: flow)
        addTreeSection("REACHED FROM · \(arriving.count)")
        if arriving.isEmpty {
            addTreeText(launches.isEmpty ? "No event leads here." : "Only the app start leads here.", color: StudioTheme.textTertiary)
        }
        for transition in arriving {
            let from = flow.screen(transition.from)?.name ?? "?"
            addTreeText("\(from) · \(flow.event(transition.event)?.title ?? "?")", font: .monospacedSystemFont(ofSize: 11.5, weight: .medium))
            addTreeText(Self.flowRoute(transition), color: StudioTheme.textSecondary)
        }
        addFlowScreenButtons(arriving.map(\.from), in: flow)
        addScreenDesign(screen)
        addFlowSource(screen.id)
    }

    /// A screen's triggers, grouped by what they are for, each a button that opens it; then a menu adding a planned
    /// trigger of any kind.
    private func buildScreenTriggers(_ screen: UserFlow.Screen) {
        addTreeSection("TRIGGERS · \(screen.events.count)")
        if screen.events.isEmpty {
            addTreeText("None yet: nothing here reacts to the user. Add one below.", color: StudioTheme.textTertiary)
        }
        for group in FlowEventGroup.allCases {
            let events = screen.events.filter { FlowEventGroup($0.kind) == group }
            guard !events.isEmpty else { continue }
            // Next to the Actions tab, the group of taps reads as what it is.
            addTreeText(group.rawValue == "Actions" ? "Taps" : group.rawValue, font: .systemFont(ofSize: 12, weight: .semibold),
                        color: StudioTheme.textSecondary)
            for event in events {
                let planned = Self.plannedActionCount(event)
                let detail = [event.isPlanned ? "Planned" : event.line.map { "L\($0)" }, planned > 0 ? Self.counted(planned, "action") : nil]
                    .compactMap { $0 }.joined(separator: " · ")
                let row = addInspectorAction(event.title + (detail.isEmpty ? "" : "  ·  " + detail),
                                             symbol: UserFlowDocumentView.eventSymbol(event.kind), action: #selector(showFlowTrigger(_:)))
                row.identifier = NSUserInterfaceItemIdentifier("flow.trigger.\(event.id)")
                row.contentTintColor = event.isPlanned ? UserFlowDocumentView.plannedColor : UserFlowDocumentView.actionColor
                row.lineBreakMode = .byTruncatingMiddle
                row.toolTip = "Open \(event.title)"
                inspectorText += "\n" + event.title
            }
        }
        let add = FlowMenuButton(frame: .zero, pullsDown: true)
        add.identifier = NSUserInterfaceItemIdentifier("flow.addTrigger")
        add.leadingSymbol = "plus.circle.fill"
        add.accent = UserFlowDocumentView.actionColor
        add.addItem(withTitle: "Add trigger")
        Self.addTriggerKinds(to: add)
        add.target = self
        add.action = #selector(flowAddTrigger(_:))
        inspectorStack.addArrangedSubview(add)
        add.widthAnchor.constraint(equalTo: inspectorStack.widthAnchor).isActive = true
    }

    /// Every trigger of a screen with its planned actions, edited in place, and a menu adding one to it.
    private func buildScreenActions(_ screen: UserFlow.Screen, in flow: UserFlow) {
        let total = screen.events.reduce(0) { $0 + Self.plannedActionCount($1) }
        addTreeSection("ACTIONS · \(total)")
        if screen.events.isEmpty {
            addTreeText("Add a trigger first: actions run when a trigger fires.", color: StudioTheme.textTertiary)
        } else if total == 0 {
            addTreeText("No planned actions yet: add one to any trigger below.", color: StudioTheme.textTertiary)
        }
        for event in screen.events {
            let tint = event.isPlanned ? UserFlowDocumentView.plannedColor : UserFlowDocumentView.actionColor
            let icon = NSImageView(image: NSImage(systemSymbolName: UserFlowDocumentView.eventSymbol(event.kind), accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold)) ?? NSImage())
            icon.contentTintColor = tint
            let title = NSTextField(labelWithString: event.title)
            title.font = .monospacedSystemFont(ofSize: 11.5, weight: .semibold)
            title.textColor = event.isPlanned ? tint : StudioTheme.textPrimary
            title.lineBreakMode = .byTruncatingTail
            let heading = NSStackView(views: [icon, title])
            heading.spacing = 6
            inspectorStack.addArrangedSubview(heading)
            inspectorStack.setCustomSpacing(6, after: heading)
            inspectorText += "\n" + event.title
            addFlowStepList(event, in: flow)
            let add = makeFlowAddPopUp(identifier: "flow.addAction.event.\(event.id)", title: "Add action")
            inspectorStack.addArrangedSubview(add)
            add.widthAnchor.constraint(equalTo: inspectorStack.widthAnchor).isActive = true
            inspectorStack.setCustomSpacing(16, after: add)
        }
    }

    @objc private func showFlowTrigger(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, raw.hasPrefix("flow.trigger.") else { return }
        showFlowDetails(String(raw.dropFirst("flow.trigger.".count)))
    }

    /// The trigger kinds a menu offers, in the library's groups, each with its icon.
    private static func addTriggerKinds(to popUp: FlowMenuButton) {
        let groups: [(String, [String])] = [
            ("Tap", ["Button", "onTapGesture", "onLongPressGesture"]),
            ("Gesture", ["onDrag", "onScroll"]),
            ("Lifecycle", ["onAppear", "onDisappear", "task", "onTimer"]),
            ("Input", ["onSubmit", "onChange"]),
            ("System", ["onOpenURL", "refreshable"]),
        ]
        var listed = Set<String>()
        for (title, kinds) in groups {
            let present = kinds.filter { FlowDesign.eventKinds.contains($0) }
            guard !present.isEmpty else { continue }
            popUp.addSection(title)
            for kind in present {
                listed.insert(kind)
                popUp.addChoice(kind, value: kind, symbol: UserFlowDocumentView.eventSymbol(kind), tint: UserFlowDocumentView.actionColor)
            }
        }
        let others = FlowDesign.eventKinds.filter { !listed.contains($0) }
        if !others.isEmpty {
            popUp.addSection("Other")
            for kind in others {
                popUp.addChoice(kind, value: kind, symbol: UserFlowDocumentView.eventSymbol(kind), tint: UserFlowDocumentView.actionColor)
            }
        }
    }

    /// Adds a planned trigger of the chosen kind to the screen, selects it and shows its Trigger tab.
    @objc private func flowAddTrigger(_ sender: NSPopUpButton) {
        guard let id = inspectedNodeID, userFlow.flow.screen(id) != nil,
              let kind = sender.selectedItem?.representedObject as? String else { return }
        flowDetailsTab = .triggers
        userFlow.addEvent(to: id, kind: kind)
    }

    /// How a transition gets to its screen.
    private static func flowRoute(_ transition: UserFlow.Transition) -> String {
        let route = transition.link != nil ? (["Planned"] + [transition.label].compactMap { $0 }).joined(separator: " · ")
            : (transition.isNavigation ? "Navigation" : (transition.via.isEmpty ? "Builds it directly" : "Through " + transition.via.joined(separator: " → ")))
        return transition.isBack ? route + " · a way back" : route
    }

    private func buildEventInfo(_ event: UserFlow.Event, on screen: UserFlow.Screen, in flow: UserFlow) {
        addTreeSection("EVENT")
        addTreeText("On \(screen.name)", font: .systemFont(ofSize: 12, weight: .semibold))
        addTreeText(Self.flowEventSummary(event.kind), color: StudioTheme.textSecondary)
        let leaving = flow.transitions.filter { $0.event == event.id }
        addTreeSection("LEADS TO · \(leaving.count)")
        if leaving.isEmpty { addTreeText("No other screen: it stays on \(screen.name).", color: StudioTheme.textTertiary) }
        for transition in leaving {
            let target = flow.screen(transition.to)?.name ?? "?"
            addTreeText((transition.via + [target]).joined(separator: " → "), font: .monospacedSystemFont(ofSize: 11.5, weight: .medium))
            addTreeText(Self.flowRoute(transition), color: StudioTheme.textSecondary)
        }
        addFlowScreenButtons(leaving.map(\.to), in: flow)
        let model = flowTree.model
        if model.hasFlow(event.id) {
            addTreeSection("FLOW")
            let counts = model.flowCounts(of: event.id)
            addTreeText("\(Self.counted(counts.conditions, "condition")), \(Self.counted(counts.actions, "action")) in its closure")
            let reach = model.reach(of: event.id)
            addTreeText(reach.functions == 0 ? "Reaches no other function in the project."
                            : "Reaches \(Self.counted(reach.functions, "function")) in \(Self.counted(reach.modules.count, "module")): "
                            + reach.modules.joined(separator: ", "),
                        color: StudioTheme.textSecondary)
        }
        if !event.sourceSteps.isEmpty {
            addTreeSection("STEPS FROM CODE")
            let outline = event.sourceSteps.map { step in
                String(repeating: "  ", count: min(step.depth, UserFlowLayout.maxIndentLevel)) + step.title
                    + (inspectedFlowStep == step.id ? "  (selected)" : "")
            }
            addTreeText(outline.joined(separator: "\n"), font: .monospacedSystemFont(ofSize: 11.5, weight: .regular),
                        color: StudioTheme.textSecondary)
        }
        addTreeSection("GO TO")
        if !event.isPlanned {
            addInspectorAction("Open in Tree", symbol: "list.bullet.indent", action: #selector(openInspectedInTree))
        }
        let back = addInspectorAction("Screen: \(screen.name)", symbol: "rectangle.portrait", action: #selector(showFlowScreen(_:)))
        back.identifier = NSUserInterfaceItemIdentifier(screen.id)
        addFlowSource(event.id)
    }

    @objc fileprivate func showFlowScreen(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        showFlowDetails(id)
    }

    /// Selects a screen, event or step in Flow. A step found in code selects its event in the map.
    func showFlowDetails(_ id: String) {
        if userFlow.flow.step(id)?.isPlanned == true { flowDetailsTab = .actions }
        if let step = userFlow.flow.step(id), !step.isPlanned {
            selectingFromFlow = true
            selectFromForceGraph(step.event)
            selectingFromFlow = false
        } else if FlowDesign.isPlanned(id) {
            selectingFromFlow = true
            selectFromForceGraph(nil)
            selectingFromFlow = false
        } else {
            selectFromForceGraph(id)
        }
        userFlow.select(id)
        showInspector()
    }

    // MARK: Design

    /// A field of the details, by its identifier: for tests and the design actions.
    func inspectorField(identifier: String) -> NSTextField? {
        inspectorControl(identifier) as? NSTextField
    }

    func inspectorPopUp(identifier: String) -> NSPopUpButton? {
        inspectorControl(identifier) as? NSPopUpButton
    }

    /// A button or a checkbox of the details, by its identifier.
    func inspectorButton(identifier: String) -> NSButton? {
        inspectorControl(identifier) as? NSButton
    }

    private func inspectorControl(_ identifier: String, in root: NSView? = nil) -> NSView? {
        var stack: [NSView] = [root ?? inspectorStack]
        while let view = stack.popLast() {
            if view.identifier?.rawValue == identifier { return view }
            stack += view.subviews
        }
        return nil
    }

    private func addFlowNameField(_ value: String) {
        let field = FlowTextField(value: value)
        field.identifier = NSUserInterfaceItemIdentifier("flow.name")
        field.font = StudioTheme.font(12.5, .medium)
        field.placeholderString = "Name"
        field.target = self
        field.action = #selector(flowNameChanged(_:))
        field.cell?.sendsActionOnEndEditing = true
        let row = InspectorPropertyRow("Name", value: field)
        inspectorStack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: inspectorStack.widthAnchor).isActive = true
    }

    /// A menu of the details in the panel's style: each item with its value, and a symbol and tint where given.
    @discardableResult
    private func addFlowPopUp(_ title: String, _ items: [(title: String, value: String)], selected: String?, identifier: String,
                              action: Selector?, in stack: NSStackView? = nil, symbol: ((String) -> String?)? = nil,
                              tint: NSColor = StudioTheme.accent) -> NSPopUpButton {
        let stack = stack ?? inspectorStack
        let popUp = FlowMenuButton(frame: .zero, pullsDown: false)
        popUp.rowTitle = title
        popUp.identifier = NSUserInterfaceItemIdentifier(identifier)
        for item in items {
            popUp.addChoice(item.title, value: item.value, symbol: item.value.isEmpty ? nil : symbol?(item.value), tint: tint)
        }
        if let selected, let index = items.firstIndex(where: { $0.value == selected }) { popUp.selectItem(at: index) }
        if let action {
            popUp.target = self
            popUp.action = action
        }
        stack.addArrangedSubview(popUp)
        popUp.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -(stack.edgeInsets.left + stack.edgeInsets.right)).isActive = true
        return popUp
    }

    /// The design part of a screen's details: add an event; for a planned screen, its name and Delete.
    private func addScreenDesign(_ screen: UserFlow.Screen) {
        addTreeSection("DESIGN")
        if screen.isPlanned {
            addTreeText("Planned here: it is not in the code. It is kept with this project, apart from the map.",
                        color: StudioTheme.textSecondary)
        }
        let isStart = userFlow.flow.startScreen == screen.id
        let start = addInspectorAction(isStart ? "Clear start screen" : "Set as start screen", symbol: isStart ? "flag.slash" : "flag",
                                       action: #selector(flowToggleStart))
        start.identifier = NSUserInterfaceItemIdentifier("flow.startScreen")
        start.toolTip = isStart ? "Leave the start to the code's entry points" : "The App start node points here and the columns start with it"
        addSavePrefabButton()
        if screen.isPlanned {
            addInspectorAction("Delete", symbol: "trash", action: #selector(flowDelete), destructive: true)
        }
    }

    /// Sets the screen the details describe as the start screen, or clears it when it already is.
    @objc private func flowToggleStart() {
        guard let id = inspectedNodeID, userFlow.flow.screen(id) != nil else { return }
        userFlow.setStartScreen(userFlow.flow.startScreen == id ? nil : id)
    }

    private func addSavePrefabButton() {
        let save = addInspectorAction("Save as prefab…", symbol: "shippingbox", action: #selector(flowSavePrefab))
        save.identifier = NSUserInterfaceItemIdentifier("flow.savePrefab")
    }

    @objc private func flowSavePrefab() {
        guard let id = inspectedNodeID else { return }
        userFlow.promptToSavePrefab(from: id)
    }

    /// An event's trigger: for a planned one its name, kind, settings and Delete; for one from code what it is.
    private func buildEventTrigger(_ event: UserFlow.Event) {
        addTreeSection("TRIGGER")
        if event.isPlanned {
            addFlowNameField(event.title)
            addFlowKindPopUp(selected: event.kind)
            if event.kind == "onTimer" { addFlowTimerControls(event) }
        } else {
            addTreeText(event.kind + (event.line.map { " · line \($0) of the code" } ?? ""), font: .systemFont(ofSize: 12, weight: .semibold))
            addTreeText("From the code: its kind and title follow the source. Plan what it should do in Actions.",
                        color: StudioTheme.textSecondary)
        }
        addTreeText(Self.flowEventSummary(event.kind), color: StudioTheme.textSecondary)
        if let comment = event.presentation?.comment { addTreeText(comment, color: StudioTheme.textSecondary) }
        if event.presentation?.disabled == true { addTreeText("Disabled", color: StudioTheme.textTertiary) }
        addTreeSection("DESIGN")
        addSavePrefabButton()
        if event.isPlanned {
            addInspectorAction("Delete", symbol: "trash", action: #selector(flowDelete), destructive: true)
        }
    }

    /// An event's planned actions, each with its parameters, and a menu to add one.
    private func buildEventActions(_ event: UserFlow.Event, in flow: UserFlow) {
        addTreeSection("ACTIONS · \(Self.plannedActionCount(event))")
        if event.steps.isEmpty {
            addTreeText(event.isPlanned ? "None yet: add one below, or drop one from the library on the event."
                            : "No planned actions: add one to plan what this event should do.", color: StudioTheme.textTertiary)
        }
        addFlowStepList(event, in: flow)
        let add = makeFlowAddPopUp(identifier: "flow.addAction", title: "Add action")
        inspectorStack.addArrangedSubview(add)
        add.widthAnchor.constraint(equalTo: inspectorStack.widthAnchor).isActive = true
    }

    /// The editors of an event's planned steps, indented as on the card.
    private func addFlowStepList(_ event: UserFlow.Event, in flow: UserFlow) {
        let design = userFlow.design
        let nodeLists = Dictionary(design.nodes.lazy.filter { $0.event == event.id }.map { ($0.id, $0.container) },
                                   uniquingKeysWith: { first, _ in first })
        let lists = Dictionary(grouping: event.visiblePlannedSteps.compactMap { step in
            nodeLists[step.id].map { (step.id, $0) }
        }, by: { $0.1 })
        for step in event.visiblePlannedSteps {
            let siblings = nodeLists[step.id].flatMap { lists[$0] }
            addFlowStepEditor(step, in: flow, isFirst: siblings?.first?.0 == step.id, isLast: siblings?.last?.0 == step.id)
        }
    }

    /// The trigger menu of a planned event, in groups as the library has them, each kind with its icon.
    private func addFlowKindPopUp(selected: String) {
        let popUp = FlowMenuButton(frame: .zero, pullsDown: false)
        popUp.identifier = NSUserInterfaceItemIdentifier("flow.kind")
        popUp.rowTitle = "Kind"
        Self.addTriggerKinds(to: popUp)
        if let index = popUp.itemArray.firstIndex(where: { ($0.representedObject as? String) == selected }) { popUp.selectItem(at: index) }
        popUp.target = self
        popUp.action = #selector(flowKindChanged(_:))
        inspectorStack.addArrangedSubview(popUp)
        popUp.widthAnchor.constraint(equalTo: inspectorStack.widthAnchor).isActive = true
    }

    /// The identifier of a step's control: `flow.step.<id>.<field>`.
    private static func flowStepIdentifier(_ id: String, _ field: String) -> NSUserInterfaceItemIdentifier {
        NSUserInterfaceItemIdentifier("flow.step.\(id).\(field)")
    }

    /// The step and the field a control of ``flowStepIdentifier(_:_:)`` edits.
    private static func flowStepField(of control: NSView) -> (id: String, field: String)? {
        guard let raw = control.identifier?.rawValue, raw.hasPrefix("flow.step."), let dot = raw.lastIndex(of: ".") else { return nil }
        let id = String(raw[raw.index(raw.startIndex, offsetBy: "flow.step.".count)..<dot])
        return id.isEmpty ? nil : (id, String(raw[raw.index(after: dot)...]))
    }

    /// A pull-down that adds a step: every action, then Condition and Delay.
    private func makeFlowAddPopUp(identifier: String, title: String) -> NSPopUpButton {
        let add = FlowMenuButton(frame: .zero, pullsDown: true)
        add.identifier = NSUserInterfaceItemIdentifier(identifier)
        add.leadingSymbol = "plus.circle.fill"
        add.addItem(withTitle: title)
        let actionTint = FlowLibraryView.color(for: .actions)
        add.addSection("Navigation")
        for kind in FlowAction.Kind.allCases where kind.isNavigation {
            add.addChoice(kind.title, value: "action:" + kind.rawValue, symbol: kind.symbol, tint: actionTint)
        }
        add.addSection("Other")
        for kind in FlowAction.Kind.allCases where !kind.isNavigation {
            add.addChoice(kind.title, value: "action:" + kind.rawValue, symbol: kind.symbol, tint: actionTint)
        }
        add.addSection("Logic")
        for logic in FlowLogic.allCases {
            add.addChoice(logic.title, value: "logic:" + logic.rawValue, symbol: logic.symbol, tint: UserFlowDocumentView.plannedColor)
        }
        add.target = self
        add.action = #selector(flowAddStep(_:))
        return add
    }

    /// The step an item of ``makeFlowAddPopUp(identifier:title:)`` adds.
    private static func flowStepContent(_ item: NSMenuItem?) -> FlowDesign.Node.Content? {
        guard let value = item?.representedObject as? String else { return nil }
        if value.hasPrefix("action:") { return FlowAction.Kind(rawValue: String(value.dropFirst(7))).map { .action($0.defaultAction) } }
        if value.hasPrefix("logic:") { return FlowLogic(rawValue: String(value.dropFirst(6)))?.defaultContent }
        return nil
    }

    /// One planned step in a box, indented as on the card: its type with move and remove buttons, then its
    /// parameters; a condition, an Else row or a delay also has a menu that adds a step inside it. The step whose row
    /// is selected on the canvas is outlined.
    private func addFlowStepEditor(_ step: UserFlow.Step, in flow: UserFlow, isFirst: Bool, isLast: Bool) {
        let box = NSStackView()
        box.orientation = .vertical
        box.alignment = .leading
        box.spacing = 2
        let indent = CGFloat(min(step.depth, UserFlowLayout.maxIndentLevel)) * 12
        box.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 9, right: 10)
        // A block's colors, as on the canvas: what it does in violet, what it depends on in blue.
        let isCondition = switch step.kind {
        case .condition, .otherwise: true
        default: false
        }
        let ink = isCondition ? StudioTheme.conditionInk : StudioTheme.actionInk
        box.wantsLayer = true
        box.layer?.cornerRadius = 8
        box.layer?.backgroundColor = (isCondition ? StudioTheme.conditionBlock : StudioTheme.actionBlock).themed
        let selected = inspectedFlowStep == step.id
        if selected {
            box.layer?.borderColor = StudioTheme.accent.themed
            box.layer?.borderWidth = 1.5
        }
        let name: (String) -> String? = { flow.screen($0)?.name }
        inspectorText += "\n" + String(repeating: "  ", count: min(step.depth, UserFlowLayout.maxIndentLevel)) + step.text(screenName: name, functions: flow.functions)
            + (selected ? "  (selected)" : "")
        let title = step.title + (step.isDisabled ? " · Disabled" : "")
        let symbol: String
        switch step.kind {
        case .action(let action): symbol = action.kind.symbol
        case .condition: symbol = FlowLogic.condition.symbol
        case .otherwise, .onComplete: symbol = "arrow.turn.down.right"
        case .delay: symbol = FlowLogic.delay.symbol
        case .loop: symbol = FlowLogic.loop.symbol
        case .animate: symbol = FlowLogic.animate.symbol
        case .source: return
        }
        // Header: icon, type, up, down, remove.
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold)) ?? NSImage())
        icon.contentTintColor = ink
        let label = StudioTheme.label(title, size: 12, weight: .semibold, color: ink)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        var header: [NSView] = [icon, label, spacer]
        // Else belongs to its condition: it moves and goes with it.
        let buttons = step.isBranch ? [] : [("up", "chevron.up", "Move up", !isFirst), ("down", "chevron.down", "Move down", !isLast),
                                     ("remove", "xmark", "Remove", true)]
        for (field, image, help, enabled) in buttons {
            let button = NSButton(image: NSImage(systemSymbolName: image, accessibilityDescription: help)?
                .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold)) ?? NSImage(),
                                  target: self, action: #selector(flowStepButton(_:)))
            button.isBordered = false
            button.identifier = Self.flowStepIdentifier(step.id, field)
            button.toolTip = help
            button.isEnabled = enabled
            button.contentTintColor = field == "remove" ? StudioTheme.danger : StudioTheme.textSecondary
            header.append(button)
        }
        let top = NSStackView(views: header)
        top.orientation = .horizontal
        top.spacing = 6
        box.addArrangedSubview(top)
        top.widthAnchor.constraint(equalTo: box.widthAnchor, constant: -20).isActive = true
        if let comment = step.presentation?.comment {
            let label = NSTextField(wrappingLabelWithString: comment)
            label.font = StudioTheme.font(11.5)
            label.textColor = StudioTheme.textSecondary
            box.addArrangedSubview(label)
            label.widthAnchor.constraint(equalTo: box.widthAnchor, constant: -20).isActive = true
        }
        if step.presentation?.collapsed != true {
            switch step.kind {
            case .action(let action):
                addFlowActionControls(action, step: step.id, in: box, flow: flow)
            case .condition(let expression):
                addFlowStepField("Condition", step.id, "expression", expression, placeholder: "Boolean expression", in: box, expression: true)
            case .delay(let seconds):
                addFlowStepField("Seconds", step.id, "seconds", step.delayExpression ?? String(format: "%g", seconds),
                                 placeholder: "Seconds expression", in: box, expression: true)
            case .loop(let expression):
                addFlowStepField("Repeat", step.id, "loop", expression, placeholder: "Count or list expression", in: box, expression: true)
            case .animate(let duration, let curve):
                addFlowStepField("Duration", step.id, "duration", duration, placeholder: "Duration in seconds", in: box, expression: true)
                addFlowPopUp("Easing", FlowAnimationCurve.allCases.map { ($0.title, $0.rawValue) }, selected: curve.rawValue,
                             identifier: Self.flowStepIdentifier(step.id, "curve").rawValue,
                             action: #selector(flowStepChanged(_:)), in: box, symbol: { _ in "point.topleft.down.to.point.bottomright.curvepath" },
                             tint: UserFlowDocumentView.plannedColor)
            case .otherwise, .onComplete, .source:
                break
            }
        }
        if step.action == nil {
            let label: String
            switch step.kind {
            case .otherwise: label = "Add to Else"
            case .onComplete: label = "Add to On Complete"
            case .delay: label = "Add after the wait"
            case .loop: label = "Add to Loop"
            case .animate: label = "Add to Animate"
            default: label = "Add to Then"
            }
            let add = makeFlowAddPopUp(identifier: Self.flowStepIdentifier(step.id, "add").rawValue, title: label)
            box.addArrangedSubview(add)
            add.widthAnchor.constraint(equalTo: box.widthAnchor, constant: -20).isActive = true
        }
        // Indented in a row as wide as the details.
        let row = NSView()
        box.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(box)
        NSLayoutConstraint.activate([
            box.topAnchor.constraint(equalTo: row.topAnchor),
            box.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            box.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: indent),
            box.trailingAnchor.constraint(equalTo: row.trailingAnchor),
        ])
        inspectorStack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: inspectorStack.widthAnchor).isActive = true
        inspectorStack.setCustomSpacing(6, after: row)
    }

    private func addFlowStepField(_ title: String, _ id: String, _ field: String, _ value: String, placeholder: String,
                                  in box: NSStackView, expression: Bool = false) {
        let control = FlowTextField(value: value, monospaced: expression)
        control.identifier = Self.flowStepIdentifier(id, field)
        control.placeholderString = placeholder
        control.target = self
        control.action = #selector(flowStepChanged(_:))
        control.cell?.sendsActionOnEndEditing = true
        var accessory: NSView?
        if expression {
            let edit = FlowPanelButton(title: "", symbol: "function", tint: UserFlowDocumentView.plannedColor, target: self,
                                       action: #selector(flowEditExpression(_:)))
            edit.identifier = Self.flowStepIdentifier(id, "edit-" + field)
            edit.toolTip = "Edit \(placeholder.lowercased())"
            edit.setAccessibilityLabel(edit.toolTip)
            edit.setContentHuggingPriority(.required, for: .horizontal)
            edit.setContentCompressionResistancePriority(.required, for: .horizontal)
            accessory = edit
        }
        let row = InspectorPropertyRow(title, value: control, accessory: accessory)
        box.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: box.widthAnchor, constant: -20).isActive = true
    }

    @objc private func flowEditExpression(_ sender: NSButton) {
        guard let (id, name) = Self.flowStepField(of: sender), name.hasPrefix("edit-") else { return }
        let fieldName = String(name.dropFirst("edit-".count))
        let root = isDetailsVisible ? inspectorStack : detailCard.stack
        let fieldID = Self.flowStepIdentifier(id, fieldName).rawValue
        guard let field = inspectorControl(fieldID, in: root) as? NSTextField else { return }
        let variables = userFlow.design.variables ?? []
        let arguments = fieldName == "stub" ? userFlow.design.node(id)?.call?.arguments ?? [] : []
        let editor = FlowTextEditor(
            title: field.placeholderString ?? "Expression",
            help: "Preview uses initial values and configured arguments. Gestures and loops supply local values during simulation.",
            initial: field.stringValue,
            preview: { source in
                var values = try FlowVariable.initialValues(variables)
                let initial = values
                for (index, argument) in arguments.enumerated() {
                    values["arg\(index + 1)"] = try? FlowExpression.evaluate(argument, variables: initial)
                }
                let result = try FlowExpression.evaluate(source, variables: values)
                return "Initial preview · \(result)"
            },
            apply: { [weak self] value in _ = self?.applyStepText(id, field: fieldName, text: value) })
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = editor
        editor.onClose = { [weak popover] in popover?.close() }
        flowExpressionPopover?.close()
        flowExpressionPopover = popover
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minX)
    }

    private func addFlowTimerControls(_ event: UserFlow.Event) {
        let settings = event.input ?? .init()
        let interval = FlowTextField(value: String(format: "%g", settings.interval), monospaced: true)
        interval.placeholderString = "Seconds between ticks"
        interval.identifier = NSUserInterfaceItemIdentifier(event.id)
        interval.toolTip = "Seconds between timer ticks"
        interval.target = self
        interval.action = #selector(flowTimerChanged(_:))
        interval.cell?.sendsActionOnEndEditing = true
        let repeats = FlowToggleButton(title: "Repeat", isOn: settings.repeats, target: self, action: #selector(flowTimerChanged(_:)))
        repeats.identifier = interval.identifier
        for row in [InspectorPropertyRow("Interval (s)", value: interval), repeats] as [NSView] {
            inspectorStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: inspectorStack.widthAnchor).isActive = true
        }
    }

    @objc private func flowTimerChanged(_ sender: NSControl) {
        guard let id = sender.identifier?.rawValue, let event = userFlow.flow.event(id), event.kind == "onTimer" else { return }
        var settings = event.input ?? .init()
        if let checkbox = sender as? NSButton {
            settings.timerRepeats = checkbox.state == .on
        } else if let interval = Double(sender.stringValue), interval.isFinite, interval >= 0.01, interval <= 3_600 {
            settings.timerInterval = interval
        } else {
            sender.stringValue = String(format: "%g", settings.interval)
            NSSound.beep()
            return
        }
        userFlow.setTrigger(id, settings)
    }

    /// The parameters of an action: target, style or detent, switches, text.
    private func addFlowActionControls(_ action: FlowAction, step id: String, in box: NSStackView, flow: UserFlow) {
        func popUp(_ title: String, _ field: String, _ items: [(title: String, value: String)], selected: String?,
                   symbol: @escaping (String) -> String?, tint: NSColor = StudioTheme.accent) {
            let control = addFlowPopUp(title, items, selected: selected, identifier: Self.flowStepIdentifier(id, field).rawValue,
                                       action: #selector(flowStepChanged(_:)), in: box, symbol: symbol, tint: tint)
            control.toolTip = field == "target" ? "The screen it shows" : nil
        }
        func check(_ field: String, _ title: String, _ on: Bool) {
            let control = FlowToggleButton(title: title, isOn: on, target: self, action: #selector(flowStepChanged(_:)))
            control.identifier = Self.flowStepIdentifier(id, field)
            box.addArrangedSubview(control)
            control.widthAnchor.constraint(equalTo: box.widthAnchor, constant: -20).isActive = true
        }
        func text(_ title: String, _ field: String, _ value: String, placeholder: String) {
            addFlowStepField(title, id, field, value, placeholder: placeholder, in: box)
        }
        let screens = [(title: "Choose a screen…", value: "")] + flow.screens.map { (title: $0.name, value: $0.id) }
        let screenSymbol: (String) -> String? = { _ in "rectangle.portrait" }
        let styleSymbol: (String) -> String? = { raw in
            switch FlowAction.PageStyle(rawValue: raw) {
            case .push?: "arrow.right"
            case .fullScreen?: "rectangle.inset.filled"
            default: "square.on.square"
            }
        }
        let detentSymbol: (String) -> String? = { raw in
            switch FlowAction.Detent(rawValue: raw) {
            case .medium?: "rectangle.bottomhalf.inset.filled"
            case .large?: "rectangle.inset.filled"
            default: "rectangle.split.1x2"
            }
        }
        let navigation = UserFlowDocumentView.navigationColor
        switch action {
        case let .openPage(target, style):
            popUp("Screen", "target", screens, selected: target ?? "", symbol: screenSymbol)
            popUp("Style", "style", FlowAction.PageStyle.allCases.map { ($0.title, $0.rawValue) }, selected: style.rawValue,
                  symbol: styleSymbol, tint: navigation)
        case let .openSheet(target, detent, grabber, swipe):
            popUp("Screen", "target", screens, selected: target ?? "", symbol: screenSymbol)
            popUp("Detent", "detent", FlowAction.Detent.allCases.map { ($0.title, $0.rawValue) }, selected: detent.rawValue,
                  symbol: detentSymbol, tint: navigation)
            check("grabber", "Grabber", grabber)
            check("swipe", "Can swipe to dismiss", swipe)
        case .popover(let target):
            popUp("Screen", "target", screens, selected: target ?? "", symbol: screenSymbol)
        case .dismissPage, .dismissSheet:
            let note = StudioTheme.label("Back to the screens that lead here.", size: 11, color: StudioTheme.textTertiary)
            box.addArrangedSubview(note)
        case .goToURL(let url):
            text("URL", "url", url, placeholder: "https://")
        case .showAlert(let title):
            text("Title", "title", title, placeholder: "Alert title")
        case .callFunction(let function):
            addFlowFunctionControls(function, step: id, in: box, catalog: flow.functions)
        case .setVariable(let name, let expression):
            let names = (userFlow.design.variables ?? []).map(\.name)
            let variables = names.contains(name) || name.isEmpty ? names : names + [name]
            popUp("Variable", "variable", [("Choose a project variable…", "")] + variables.map { ($0, $0) }, selected: name,
                  symbol: { _ in "x.squareroot" }, tint: UserFlowDocumentView.plannedColor)
            addFlowStepField("Value", id, "variableExpression", expression, placeholder: "Value expression", in: box, expression: true)
        }
    }

    private func addFlowFunctionControls(_ function: FlowFunctionReference?, step id: String, in box: NSStackView,
                                         catalog: FlowFunctionCatalog) {
        func note(_ text: String, font: NSFont = StudioTheme.font(11.5), color: NSColor = StudioTheme.textSecondary) {
            let label = NSTextField(wrappingLabelWithString: text)
            label.font = font
            label.textColor = color
            box.addArrangedSubview(label)
            label.widthAnchor.constraint(equalTo: box.widthAnchor, constant: -20).isActive = true
        }

        if let function {
            note(function.signature.title, font: StudioTheme.font(11.5, .medium), color: StudioTheme.textPrimary)
            switch catalog.resolve(function) {
            case .available(let choice): note(choice.location, font: StudioTheme.font(10.5), color: StudioTheme.textTertiary)
            case .missing: note("Function unavailable in this map.")
            case .ambiguous: note("Several functions match. Choose a specific declaration.")
            }
        }
        let choose = FlowPanelButton(title: function == nil ? "Choose Function…" : "Change Function…", symbol: "function",
                                     tint: UserFlowDocumentView.plannedColor, target: self, action: #selector(flowChooseFunction(_:)))
        choose.identifier = Self.flowStepIdentifier(id, "chooseFunction")
        choose.isEnabled = !catalog.isEmpty
        var controls = [choose]
        if function != nil {
            let clear = FlowPanelButton(title: "Clear", symbol: "xmark", target: self, action: #selector(flowClearFunction(_:)))
            clear.identifier = Self.flowStepIdentifier(id, "clearFunction")
            clear.setAccessibilityLabel("Clear function")
            controls.append(clear)
        }
        let buttons = NSStackView(views: controls)
        buttons.spacing = 6
        box.addArrangedSubview(buttons)
        if catalog.isEmpty { note("This map has no imported functions.") }
        if let function {
            let settings = userFlow.design.node(id)?.call ?? .init()
            for (index, parameter) in function.signature.inputs.enumerated() {
                let value = (settings.arguments ?? []).indices.contains(index) ? settings.arguments?[index] ?? "" : ""
                addFlowStepField(parameter, id, "arg\(index)", value, placeholder: "Argument \(index + 1) expression", in: box, expression: true)
            }
            addFlowStepField("Result variable", id, "result", settings.resultVariable ?? "", placeholder: "Optional project variable", in: box)
            addFlowStepField("Simulated return", id, "stub", settings.stub ?? "", placeholder: "Simulated return expression", in: box, expression: true)
        }
        let explanation = "Planning only. The simulator uses the simulated return without executing Swift."
        note(explanation, color: StudioTheme.textTertiary)
        inspectorText += "\n" + explanation
    }

    @objc private func flowChooseFunction(_ sender: NSButton) {
        guard let (id, _) = Self.flowStepField(of: sender), case .callFunction(let function)? = userFlow.design.action(id),
              sender.window != nil else { return }
        flowFunctionPopover?.close()
        let popover = NSPopover()
        popover.behavior = .transient
        let picker = FlowFunctionPicker(catalog: userFlow.flow.functions, selected: function) { [weak self] reference in
            guard let self, case .callFunction? = userFlow.design.action(id),
                  userFlow.flow.functions.resolve(reference).choice != nil else { return }
            flowFunctionPopover?.close()
            flowFunctionPopover = nil
            userFlow.setAction(id, .callFunction(function: reference))
        }
        popover.contentViewController = picker
        popover.contentSize = picker.preferredContentSize
        flowFunctionPopover = popover
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minX)
    }

    @objc private func flowClearFunction(_ sender: NSButton) {
        guard let (id, _) = Self.flowStepField(of: sender), case .callFunction? = userFlow.design.action(id) else { return }
        userFlow.setAction(id, .callFunction(function: nil))
    }

    /// A parameter of a step was changed in the details.
    @objc private func flowStepChanged(_ sender: NSControl) {
        guard let (id, field) = Self.flowStepField(of: sender), let node = userFlow.design.node(id) else { return }
        let text = sender.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if sender is NSTextField {
            if applyStepText(id, field: field, text: text) { return }
        }
        if case let .animate(duration, _) = node.content, field == "curve",
           let raw = (sender as? NSPopUpButton)?.selectedItem?.representedObject as? String,
           let curve = FlowAnimationCurve(rawValue: raw) {
            userFlow.setContent(id, .animate(duration: duration, curve: curve))
            return
        }
        guard let action = node.action else { return }
        let popUpValue = (sender as? NSPopUpButton)?.selectedItem?.representedObject as? String
        let isOn = (sender as? NSButton)?.state == .on
        var changed = action
        switch (action, field) {
        case (_, "target"):
            changed = action.withTarget(popUpValue.flatMap { $0.isEmpty ? nil : $0 })
        case (.openPage(let target, _), "style"):
            guard let style = popUpValue.flatMap(FlowAction.PageStyle.init(rawValue:)) else { return }
            changed = .openPage(target: target, style: style)
        case let (.openSheet(target, _, grabber, swipe), "detent"):
            guard let detent = popUpValue.flatMap(FlowAction.Detent.init(rawValue:)) else { return }
            changed = .openSheet(target: target, detent: detent, grabber: grabber, swipeToDismiss: swipe)
        case let (.openSheet(target, detent, _, swipe), "grabber"):
            changed = .openSheet(target: target, detent: detent, grabber: isOn, swipeToDismiss: swipe)
        case let (.openSheet(target, detent, grabber, _), "swipe"):
            changed = .openSheet(target: target, detent: detent, grabber: grabber, swipeToDismiss: isOn)
        case (.goToURL, "url"):
            changed = .goToURL(url: sender.stringValue.trimmingCharacters(in: .whitespacesAndNewlines))
        case (.showAlert, "title"):
            changed = .showAlert(title: text)
        case (.setVariable(_, let expression), "variable"):
            changed = .setVariable(name: popUpValue ?? "", expression: expression)
        default:
            return
        }
        guard changed != action else { return }
        userFlow.setAction(id, changed)
    }

    @discardableResult
    private func applyStepText(_ id: String, field: String, text source: String) -> Bool {
        guard let node = userFlow.design.node(id) else { return false }
        let text = source.trimmingCharacters(in: .whitespacesAndNewlines)
        switch (node.content, field) {
        case (.condition(let old), "expression"):
            if !text.isEmpty, text != old { userFlow.setContent(id, .condition(expression: text)) }
        case (.delay, "seconds"):
            userFlow.setDelayExpression(id, text)
        case (.loop, "loop"):
            if !text.isEmpty { userFlow.setContent(id, .loop(expression: text)) }
        case (.animate(_, let curve), "duration"):
            if !text.isEmpty { userFlow.setContent(id, .animate(duration: text, curve: curve)) }
        case (.action(.setVariable(let name, _)), "variableExpression"):
            if !text.isEmpty { userFlow.setAction(id, .setVariable(name: name, expression: text)) }
        case (.action(.callFunction(let function)), _):
            var settings = node.call ?? .init()
            switch field {
            case "result": settings.resultVariable = text.isEmpty ? nil : text
            case "stub": settings.stub = text.isEmpty ? nil : text
            default:
                guard field.hasPrefix("arg"), let index = Int(field.dropFirst(3)), let function,
                      function.signature.inputs.indices.contains(index) else { return false }
                var arguments = settings.arguments ?? []
                if arguments.count <= index { arguments += Array(repeating: "", count: index + 1 - arguments.count) }
                arguments[index] = text
                while arguments.last == "" { arguments.removeLast() }
                settings.arguments = arguments.isEmpty ? nil : arguments
            }
            userFlow.setCall(id, settings)
        default:
            return false
        }
        return true
    }

    /// Up, Down or Remove on a step in the details.
    @objc private func flowStepButton(_ sender: NSButton) {
        guard let (id, field) = Self.flowStepField(of: sender) else { return }
        switch field {
        case "up": userFlow.moveStep(id, by: -1)
        case "down": userFlow.moveStep(id, by: 1)
        case "remove": userFlow.remove(id)
        default: break
        }
    }

    /// An add menu: a new step at the end of the event's own steps, or inside the condition, Else row or delay the
    /// menu belongs to.
    @objc private func flowAddStep(_ sender: NSPopUpButton) {
        guard let content = Self.flowStepContent(sender.selectedItem) else { return }
        if let raw = sender.identifier?.rawValue, raw.hasPrefix("flow.addAction.event.") {
            // From a screen's Actions tab: the screen stays selected and the action is edited in place.
            flowDetailsTab = .actions
            userFlow.addStep(content, into: FlowDesign.Container(event: String(raw.dropFirst("flow.addAction.event.".count))), selectsIt: false)
        } else if let (id, _) = Self.flowStepField(of: sender) {
            guard let container = userFlow.design.container(into: id) else { return }
            userFlow.addStep(content, into: container)
        } else if let event = inspectedNodeID {
            userFlow.addStep(content, into: FlowDesign.Container(event: event))
        }
    }

    @objc private func flowNameChanged(_ sender: NSTextField) {
        guard let id = inspectedNodeID, FlowDesign.isPlanned(id) else { return }
        userFlow.rename(id, to: sender.stringValue)
    }

    @objc private func flowKindChanged(_ sender: NSPopUpButton) {
        guard let id = inspectedNodeID, let kind = sender.titleOfSelectedItem else { return }
        userFlow.setKind(id, kind)
    }

    @objc private func flowAddEvent() {
        guard let id = inspectedNodeID else { return }
        userFlow.addEvent(to: id)
    }

    @objc private func flowDelete() {
        guard let id = inspectedNodeID, FlowDesign.isPlanned(id) else { return }
        userFlow.remove(id)
    }

    // MARK: Library

    /// Tells the library which screen its triggers go on and which event its actions go on.
    fileprivate func updateLibraryTarget() {
        flowLibrary.targetScreenName = userFlow.targetScreen.flatMap { userFlow.flow.screen($0)?.name }
        flowLibrary.targetEventName = userFlow.targetEvent.flatMap { userFlow.flow.event($0)?.title }
    }

    /// A chip of the library was clicked: a template adds its screen where it shows; a trigger goes on the selected
    /// screen, or the screen of the selected event; an action goes on the selected event (or the event of the
    /// selected step, or inside the selected condition, Else row or delay), else on a new button on the selected
    /// screen. Without a selection nothing is added.
    fileprivate func addFromLibrary(_ item: FlowLibraryItem) {
        if let prefab = item.prefab {
            if userFlow.insertPrefab(prefab, on: userFlow.targetScreen) == nil { NSSound.beep() }
            view.window?.makeFirstResponder(userFlow.documentView)
            return
        }
        switch item.content {
        case .screen(let template):
            userFlow.addScreen(from: template)
        case .event(let kind):
            guard let screen = userFlow.targetScreen else { return NSSound.beep() }
            userFlow.addEvent(to: screen, kind: kind)
        case .action, .logic:
            guard let content = item.stepContent else { return }
            if let container = userFlow.targetContainer {
                userFlow.addStep(content, into: container)
            } else if let screen = userFlow.targetScreen {
                userFlow.addTrigger(on: screen, with: content)
            } else {
                return NSSound.beep()
            }
        }
        // The keyboard goes back to the flow, so Delete removes what was added.
        view.window?.makeFirstResponder(userFlow.documentView)
    }

    /// Opens the event the details describe in Tree, rooted at it.
    @objc fileprivate func openInspectedInTree() {
        guard let id = inspectedNodeID else { return }
        setViewMode(.tree)
        flowTree.focus(id)
    }
}
