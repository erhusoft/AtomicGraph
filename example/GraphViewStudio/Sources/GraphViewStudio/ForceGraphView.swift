import AppKit
import QuartzCore

/// An Obsidian-style global graph: glowing nodes sized by degree, colored by group and laid out by a live force
/// simulation. Inputs and derived values come from ``ForceGraphModel``.
@MainActor
final class ForceGraphView: NSView {
    let model: ForceGraphModel
    let simulation = ForceSimulation()
    var onNodeSelected: ((String?) -> Void)?
    var onNodeDoubleClicked: ((String) -> Void)?
    /// ⌘-click on a node.
    var onNodeCommandClicked: ((String) -> Void)?
    /// Nodes of a path to draw over the links, in order.
    var highlightedPath: [String] = [] { didSet { needsDisplay = true } }
    var onDepthChanged: ((Int) -> Void)?
    var onZoomChanged: ((CGFloat) -> Void)?
    /// Extra live counters to show in the HUD (for example the explorer's own graph).
    var externalStats: (() -> String)?
    var animates = true {
        didSet { updateAnimation() }
    }

    var zoom: CGFloat = 1 {
        didSet { if zoom != oldValue { onZoomChanged?(zoom) } }
    }
    private(set) var offset = NSPoint.zero {
        didSet { if offset != oldValue { onViewportChanged?() } }
    }
    /// The view moved (pan) or its nodes moved (a simulation frame): anything placed over a node must follow it.
    var onViewportChanged: (() -> Void)?
    var topology = ForceGraphTopology()
    var radii: [Double] = []
    var bucketOf: [Int] = []
    var bucketColors: [NSColor] = []
    let sprites = NodeSpriteCache()
    /// The last images of the frame's software rasters (links and nodes, or links then nodes when something is drawn
    /// between them), so a redraw where nothing moved does not rasterize them again.
    let rasterCaches = [SoftwareRasterCache(), SoftwareRasterCache()]
    /// The group blobs of the last Groups frame, and their fills, reused while no node moves.
    var groupBlobCache: GroupBlobCache?
    let blobRasterCache = SoftwareRasterCache()
    /// The glow of the focused node's links, and the dot grid, as last drawn.
    struct GlowKey: Equatable {
        var segments: [CGPoint]
        var color: UInt32
        var width: CGFloat
    }
    struct GridKey: Equatable {
        var spacing: CGFloat
        var start: CGPoint
    }
    let glowDrawing = CachedDrawing<GlowKey>()
    let gridDrawing = CachedDrawing<GridKey>()
    /// Node shapes and link styles from the graph's types, keyed by node id and ``linkKey(_:_:)``.
    private(set) var nodeShapes: [String: GraphNodeShape] = [:]
    private(set) var linkStyles: [String: GraphLinkType] = [:]
    /// The same, indexed like ``topology`` so a frame does no dictionary lookups.
    private var shapeOf: [GraphNodeShape] = []
    private var linkStyleOf: [Int] = []
    private var linkStyleList: [GraphLinkType] = []
    private var displayLinkHandle: CADisplayLink?
    var needsInitialFit = true

    // Mode state.
    var mode: ForceGraphMode = .global
    var camera = ForceGraphCamera()
    var pan3D = NSPoint.zero
    var autoRotate = true
    var depthField = true
    var spread3D = 0.6
    var cameraSpeed = 0.3
    var depthScale3D = 0.5
    var depthCache: [Double] = []
    var depthCacheSpread = -1.0
    var timeline: ForceGraphTimeline?
    var timelineTime = 0.0
    var isPlayingTimeline = false
    var showsNeighborLinks = true
    var pinnedLocalIndex: Int?
    private var frameCount = 0
    private var lastFrameTime = CFAbsoluteTimeGetCurrent()
    private var fps = 0.0
    /// Frame cost, as exponential moving averages over recent frames (seconds), for the rule HUD and benchmarks.
    private(set) var averageTickDuration: TimeInterval = 0
    private(set) var averageDrawDuration: TimeInterval = 0
    private(set) var lastDrawDuration: TimeInterval = 0
    /// Device pixels per point of the last frame drawn (2 on a Retina display), for benchmarks.
    private(set) var lastDrawScale: CGFloat = 1
    var framesPerSecond: Double { simulation.isActive ? fps : 0 }

    private enum Drag {
        case none
        case panning(start: NSPoint, origin: NSPoint, moved: Bool)
        case node(index: Int, start: NSPoint, moved: Bool)
        case orbit(start: NSPoint, yaw: Double, pitch: Double, moved: Bool)
        case pan3D(start: NSPoint, origin: NSPoint, moved: Bool)
    }
    private var drag = Drag.none

    // Overlay chrome.
    /// Called after filters, groups or settings change from inside the view, so other controls can follow.
    var onOptionsChanged: (() -> Void)?
    let statsLabel = NSTextField(labelWithString: "")
    let emptyLabel = NSTextField(labelWithString: "Open or generate a map to explore its graph")
    let zoomColumn = NSStackView()
    let localPanel = ForceGraphPanel(title: "Local Graph", symbol: "scope")
    let localDepthLabel = NSTextField(labelWithString: "Depth 2")
    let localDepthSlider = NSSlider()
    let groupsPanel = ForceGraphPanel(title: "Groups", symbol: "circle.hexagongrid")
    let groupRulesStack = NSStackView()
    let groupsQuery = NSSearchField()
    let sizeLegend = ForceGraphPanel(title: "Legend", symbol: "circle.circle")
    let threeDPanel = ForceGraphPanel(title: "3D View", symbol: "rotate.3d")
    let forces3DPanel = ForceGraphPanel(title: "3D Forces", symbol: "cube.transparent")
    let historyPanel = ForceGraphPanel(title: "History", symbol: "clock.arrow.circlepath")
    let historyBuckets = NSStackView()
    let historyStats = NSTextField(labelWithString: "")
    let timelineBar = ForceGraphTimelineBar(frame: .zero)

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    /// Called after a group is hidden or shown from inside the view (popover, groups panel), so the owner can update
    /// what else reads the hidden groups.
    var onGroupsChanged: (() -> Void)?

    override convenience init(frame frameRect: NSRect) {
        self.init(frame: frameRect, model: ForceGraphModel())
    }

    init(frame frameRect: NSRect, model: ForceGraphModel) {
        self.model = model
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = StudioTheme.canvas.themed
        // Since macOS 14 views may draw outside their bounds; the canvas fill must not paint over the toolbar above.
        clipsToBounds = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
        buildChrome()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: Data

    func setGraph(nodes: [CallMapNode], edges: [CallMapEdge]) {
        let previous = currentPositions()
        model.setGraph(nodes: nodes, edges: edges)
        if !nodes.contains(where: { previous[$0.id] != nil }) {
            needsInitialFit = true
            positionCache.removeAll()
        }
        syncTopology(previous: positionCache)
        rebuildGroupRules()
        onOptionsChanged?()
    }

    /// Applies the shapes and link styles of the graph's types.
    func setStyles(nodeShapes: [String: GraphNodeShape], linkStyles: [String: GraphLinkType]) {
        guard nodeShapes != self.nodeShapes || linkStyles != self.linkStyles else { return }
        self.nodeShapes = nodeShapes
        self.linkStyles = linkStyles
        rebuildStyleIndex()
        needsDisplay = true
    }

    func shape(forNode id: String) -> GraphNodeShape { nodeShapes[id] ?? .circle }

    private func rebuildStyleIndex() {
        shapeOf = nodeShapes.isEmpty ? [] : topology.ids.map { nodeShapes[$0] ?? .circle }
        linkStyleList = []
        linkStyleOf = []
        guard !linkStyles.isEmpty else { return }
        var indexByKey: [String: Int] = [:]
        linkStyleOf = topology.links.map { link in
            guard link.source < topology.ids.count, link.target < topology.ids.count,
                  let style = linkStyles[Self.linkKey(topology.ids[link.source], topology.ids[link.target])] else { return -1 }
            let key = "\(style.id)"
            if let index = indexByKey[key] { return index }
            linkStyleList.append(style)
            indexByKey[key] = linkStyleList.count - 1
            return linkStyleList.count - 1
        }
    }

    func setScope(_ ids: Set<String>?) {
        model.scope = ids
        syncTopology(previous: currentPositions())
    }

    func setSearchMatches(_ matches: Set<String>) {
        model.searchMatches = matches
        needsDisplay = true
    }

    /// Selects a node without notifying ``onNodeSelected`` (used to mirror the selection made elsewhere).
    func select(_ id: String?, center: Bool = false) {
        let changed = id != model.selectedID
        model.selectedID = id
        if changed && mode == .local {
            updateLocalPin()
            simulation.reheat(0.4)
            needsInitialFit = true
            updateAnimation()
        }
        updateEmptyState()
        if center, mode != .threeD, let id, let index = topology.indexByID[id] {
            let point = simulation.position(index)
            offset = NSPoint(x: bounds.midX - point.x * zoom, y: bounds.midY - point.y * zoom)
        }
        needsDisplay = true
    }

    /// The color a module has in the graph, so the sidebar and inspector match it.
    func color(forModule module: String, override: NSColor? = nil) -> NSColor {
        if let override { return override }
        guard let group = model.groups.first(where: { $0.name == module }) else { return StudioTheme.neutralNode }
        return StudioTheme.groupPalette[group.colorIndex % StudioTheme.groupPalette.count]
    }

    func setScopeState(local: Bool, canBeLocal: Bool, depth: Int) {
        localDepthLabel.stringValue = "Depth \(depth)"
        localDepthSlider.integerValue = min(5, depth)
    }

    /// Last known position of every node seen so far, so nodes hidden by a filter or a local scope come back
    /// where they were.
    var positionCache: [String: CGPoint] = [:]

    func currentPositions() -> [String: CGPoint] {
        if simulation.count == topology.ids.count {
            for (index, id) in topology.ids.enumerated() { positionCache[id] = simulation.position(index) }
        }
        return positionCache
    }

    func setHiddenGroups(_ groups: Set<String>) {
        model.hiddenGroups = groups
        groupsDidChange()
    }

    /// Applies a change of the hidden groups made outside the view (for example through the shared attribute).
    func groupsDidChange() {
        syncTopology(previous: currentPositions())
        rebuildGroupRules()
        onOptionsChanged?()
    }

    func syncTopology(previous: [String: CGPoint]) {
        let next = model.topology
        if next != topology || simulation.count != next.ids.count {
            topology = next
            pinnedLocalIndex = nil
            simulation.reset(topology: next, previous: previous)
            depthCache = []
            updateLocalPin()
            rebuildStyleIndex()
        }
        radii = model.radii
        rebuildColorBuckets()
        updateEmptyState()
        if !topology.ids.contains(where: { previous[$0] != nil }) && !topology.ids.isEmpty && !animates {
            settle(maxTicks: 160)
        }
        updateAnimation()
        updateStats()
        needsDisplay = true
    }

    private func rebuildColorBuckets() {
        bucketColors = StudioTheme.groupPalette
        bucketOf = []
        bucketOf.reserveCapacity(topology.ids.count)
        var overrideBuckets: [NSColor: Int] = [:]
        for index in topology.ids.indices {
            if let color = topology.colorOverrides[index] {
                if let bucket = overrideBuckets[color] {
                    bucketOf.append(bucket)
                } else {
                    overrideBuckets[color] = bucketColors.count
                    bucketOf.append(bucketColors.count)
                    bucketColors.append(color)
                }
            } else {
                bucketOf.append(topology.groupIndex[index] % StudioTheme.groupPalette.count)
            }
        }
    }

    // MARK: Simulation

    /// Runs the simulation synchronously until it cools down or `maxTicks` is reached.
    func settle(maxTicks: Int) {
        var ticks = 0
        while simulation.isActive && ticks < maxTicks {
            simulation.tick(topology: topology, settings: model.settings)
            ticks += 1
        }
        needsDisplay = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateAnimation()
    }

    override func viewDidHide() {
        super.viewDidHide()
        // A full-screen image at 2× is tens of megabytes: keep it only while the view shows it.
        for cache in rasterCaches + [blobRasterCache] { cache.removeAll() }
        glowDrawing.removeAll()
        gridDrawing.removeAll()
        updateAnimation()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        updateAnimation()
    }

    func updateAnimation() {
        let running = animates && window != nil && !isHiddenOrHasHiddenAncestor && !topology.ids.isEmpty
            && (simulation.isActive || needsContinuousFrames)
        if running {
            if displayLinkHandle == nil {
                let link = displayLink(target: self, selector: #selector(step(_:)))
                link.add(to: .main, forMode: .common)
                displayLinkHandle = link
            }
            displayLinkHandle?.isPaused = false
        } else {
            displayLinkHandle?.isPaused = true
        }
    }

    @objc private func step(_ link: CADisplayLink) { advanceFrame() }

    /// One animation frame: a simulation tick and the continuous animations.
    func advanceFrame() {
        let continuous = advanceContinuousAnimations()
        guard simulation.isActive || continuous else {
            updateAnimation()
            return
        }
        if simulation.isActive {
            simulation.tick(topology: topology, settings: model.settings)
            averageTickDuration = averageTickDuration == 0 ? simulation.lastTickDuration
                : averageTickDuration * 0.9 + simulation.lastTickDuration * 0.1
            if needsInitialFit && (simulation.alpha < 0.6 || topology.ids.count < 40) && bounds.width > 100 {
                if mode == .threeD { fit3D() } else { fitAll() }
                if simulation.alpha < 0.03 { needsInitialFit = false }
            }
        }
        frameCount += 1
        let now = CFAbsoluteTimeGetCurrent()
        if now - lastFrameTime >= 0.5 {
            fps = Double(frameCount) / (now - lastFrameTime)
            frameCount = 0
            lastFrameTime = now
            updateStats()
        }
        needsDisplay = true
        onViewportChanged?()
    }

    /// Moves the view by `delta` points.
    func pan(by delta: NSPoint) {
        offset = NSPoint(x: offset.x + delta.x, y: offset.y + delta.y)
        needsInitialFit = false
        needsDisplay = true
    }

    /// Puts a node in the middle of the view.
    func centerOn(_ id: String) {
        guard let index = topology.indexByID[id], index < simulation.count else { return }
        let point = simulation.position(index)
        offset = NSPoint(x: bounds.midX - point.x * zoom, y: bounds.midY - point.y * zoom)
        needsInitialFit = false
        needsDisplay = true
    }

    func updateStats() {
        let graph = model.graph
        var parts = ["\(topology.ids.count) nodes", "\(topology.links.count) links",
                     "AtomicGraph \(graph.counter(for: .nodes)) attrs / \(graph.counter(for: .updates)) updates"]
        if simulation.isActive && fps > 0 {
            parts.append(String(format: "%.0f fps", fps))
        }
        statsLabel.stringValue = parts.joined(separator: "  ·  ")
        statsLabel.toolTip = (externalStats?() ?? "") + String(format: "\nLast simulation tick: %.2f ms", simulation.lastTickDuration * 1000)
    }

    // MARK: Geometry

    func viewPoint(forNode id: String) -> NSPoint? {
        guard let index = topology.indexByID[id], index < simulation.count else { return nil }
        return toView(simulation.position(index))
    }

    func worldPosition(forNode id: String) -> CGPoint? {
        guard let index = topology.indexByID[id], index < simulation.count else { return nil }
        return simulation.position(index)
    }

    func toView(_ point: CGPoint) -> NSPoint {
        NSPoint(x: point.x * zoom + offset.x, y: point.y * zoom + offset.y)
    }

    private func toWorld(_ point: NSPoint) -> CGPoint {
        CGPoint(x: (point.x - offset.x) / zoom, y: (point.y - offset.y) / zoom)
    }

    func nodeID(at point: NSPoint) -> String? {
        nodeIndex(at: point).map { topology.ids[$0] }
    }

    private func nodeIndex(at point: NSPoint) -> Int? {
        var best: Int?
        var bestDistance = CGFloat.greatestFiniteMagnitude
        let screen = screenGeometry()
        for index in screen.points.indices where screen.visible[index] {
            let center = screen.points[index]
            let distance = hypot(center.x - point.x, center.y - point.y)
            let reach = max(screen.sizes[index], 5) + 4
            if distance <= reach && distance < bestDistance {
                best = index
                bestDistance = distance
            }
        }
        return best
    }

    /// Width on the trailing side that an overlay covers, such as the docked detail card; Fit keeps the graph clear of it.
    var trailingInset: CGFloat = 0

    func fitAll() {
        if mode == .threeD {
            fit3D()
            return
        }
        guard simulation.count > 0, bounds.width > 50, bounds.height > 50 else { return }
        var minX = CGFloat.greatestFiniteMagnitude, minY = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude, maxY = -CGFloat.greatestFiniteMagnitude
        for index in 0..<simulation.count {
            let point = simulation.position(index)
            minX = min(minX, point.x); maxX = max(maxX, point.x)
            minY = min(minY, point.y); maxY = max(maxY, point.y)
        }
        let width = max(120, maxX - minX), height = max(120, maxY - minY)
        // Leave the trailing overlay (the docked detail card) clear when there is room for the graph beside it.
        let inset = bounds.width - trailingInset > 300 ? trailingInset : 0
        let scale = min((bounds.width - inset - 140) / width, (bounds.height - 140) / height)
        zoom = max(0.05, min(2.5, scale))
        offset = NSPoint(x: (bounds.width - inset) / 2 - (minX + maxX) / 2 * zoom, y: bounds.midY - (minY + maxY) / 2 * zoom)
        needsDisplay = true
    }

    func setZoom(_ value: CGFloat, around point: NSPoint? = nil) {
        let anchor = point ?? NSPoint(x: bounds.midX, y: bounds.midY)
        let world = toWorld(anchor)
        zoom = max(0.05, min(6, value))
        offset = NSPoint(x: anchor.x - world.x * zoom, y: anchor.y - world.y * zoom)
        needsInitialFit = false
        needsDisplay = true
    }

    // MARK: Interaction

    /// Strokes line segments (pairs of points) in batches of `batch`. Core Graphics rasterizes one stroked path with
    /// every crossing inside it resolved together, a cost that grows with the square of the crossing lines: a single
    /// path of 16,000 long links took minutes. Small batches keep each path's crossings bounded.
    static func strokeSegments(_ points: [CGPoint], in context: CGContext, batch: Int = 24) {
        let step = max(2, batch * 2)
        var start = 0
        while start + 1 < points.count {
            let end = min(points.count, start + step) & ~1
            context.strokeLineSegments(between: Array(points[start..<end]))
            start = end
        }
    }

    func selectNode(at point: NSPoint) {
        let id = nodeID(at: point)
        // The Local graph is built around the selection: a click in empty space keeps it instead of emptying the view.
        if id == nil && mode == .local && model.selectedID != nil { return }
        model.selectedID = id
        needsDisplay = true
        onNodeSelected?(id)
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let hovered = nodeID(at: point)
        if hovered != model.hoveredID {
            model.hoveredID = hovered
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        if model.hoveredID != nil {
            model.hoveredID = nil
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        if event.modifierFlags.contains(.command), let id = nodeID(at: point) {
            onNodeCommandClicked?(id)
            return
        }
        if event.clickCount == 2, let id = nodeID(at: point) {
            onNodeDoubleClicked?(id)
            return
        }
        if mode == .threeD {
            if event.modifierFlags.contains(.shift) {
                drag = .pan3D(start: point, origin: pan3D, moved: false)
            } else {
                drag = .orbit(start: point, yaw: camera.yaw, pitch: camera.pitch, moved: false)
            }
            return
        }
        if let index = nodeIndex(at: point) {
            drag = .node(index: index, start: point, moved: false)
        } else {
            drag = .panning(start: point, origin: offset, moved: false)
            NSCursor.closedHand.push()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        switch drag {
        case let .panning(start, origin, _):
            offset = NSPoint(x: origin.x + point.x - start.x, y: origin.y + point.y - start.y)
            drag = .panning(start: start, origin: origin, moved: true)
            needsInitialFit = false
            needsDisplay = true
        case let .node(index, start, moved):
            if !moved && hypot(point.x - start.x, point.y - start.y) < 3 { return }
            simulation.pin(index, at: toWorld(point))
            simulation.alphaTarget = 0.25
            simulation.reheat(0.25)
            drag = .node(index: index, start: start, moved: true)
            updateAnimation()
            needsDisplay = true
        case let .orbit(start, yaw, pitch, _):
            camera.yaw = yaw + Double(point.x - start.x) * 0.008
            camera.pitch = max(-1.35, min(1.35, pitch + Double(point.y - start.y) * 0.008))
            drag = .orbit(start: start, yaw: yaw, pitch: pitch, moved: true)
            needsDisplay = true
        case let .pan3D(start, origin, _):
            pan3D = NSPoint(x: origin.x + point.x - start.x, y: origin.y + point.y - start.y)
            drag = .pan3D(start: start, origin: origin, moved: true)
            needsDisplay = true
        case .none:
            break
        }
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        switch drag {
        case let .panning(_, _, moved):
            NSCursor.pop()
            if !moved { selectNode(at: point) }
        case let .node(index, _, moved):
            if moved {
                simulation.alphaTarget = 0
                simulation.unpin(index)
                updateAnimation()
            } else {
                selectNode(at: point)
            }
        case let .orbit(_, _, _, moved), let .pan3D(_, _, moved):
            if !moved { selectNode(at: point) }
        case .none:
            break
        }
        drag = .none
    }

    override func scrollWheel(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if mode == .threeD {
            let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.01 : event.scrollingDeltaY * 0.08
            zoom = max(0.05, min(6, zoom * (1 + delta)))
            needsDisplay = true
            return
        }
        if event.hasPreciseScrollingDeltas && !event.modifierFlags.contains(.command) {
            offset.x += event.scrollingDeltaX
            offset.y += event.scrollingDeltaY
            needsInitialFit = false
            needsDisplay = true
        } else {
            let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.01 : event.scrollingDeltaY * 0.08
            setZoom(zoom * (1 + delta), around: point)
        }
    }

    override func magnify(with event: NSEvent) {
        if mode == .threeD {
            zoom = max(0.05, min(6, zoom * (1 + event.magnification)))
            needsDisplay = true
            return
        }
        setZoom(zoom * (1 + event.magnification), around: convert(event.locationInWindow, from: nil))
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        let start = CACurrentMediaTime()
        drawGraph(dirtyRect)
        lastDrawDuration = CACurrentMediaTime() - start
        averageDrawDuration = averageDrawDuration == 0 ? lastDrawDuration : averageDrawDuration * 0.9 + lastDrawDuration * 0.1
    }

    private func drawGraph(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        lastDrawScale = max(1, abs(context.userSpaceToDeviceSpaceTransform.a))
        StudioTheme.canvas.setFill()
        dirtyRect.intersection(bounds).fill()
        let screen = screenGeometry()
        if mode == .threeD {
            draw3D(context, screen: screen)
            return
        }
        drawDotGrid(context)
        let count = screen.points.count
        guard count > 0 else { return }
        let positions = screen.points
        let visible = bounds.insetBy(dx: -60, dy: -60)
        let frame = frameBuckets(screen: screen)
        let bucketOf = frame.of
        let bucketColors = frame.colors
        if mode == .groups { drawGroupBlobs(context, screen: screen, scale: max(1, abs(context.userSpaceToDeviceSpaceTransform.a))) }
        let focus = model.focus
        let focusIndices: Set<Int>? = focus.map { Set($0.compactMap { topology.indexByID[$0] }) }
        let focusCenter = (model.hoveredID ?? model.selectedID).flatMap { topology.indexByID[$0] }
        let settings = model.settings
        let filters = model.filters
        let lineWidth = max(0.35, (0.3 + settings.lineThickness * 2.4) * min(1.4, sqrt(zoom)))

        // Links, batched per color bucket of their source.
        context.setLineCap(.round)
        // Segment lists (start, end, start, end…), stroked in small batches by `strokeSegments`.
        var bucketPaths = [[CGPoint]](repeating: [], count: bucketColors.count)
        var highlighted: [CGPoint] = []
        var styledPaths = linkStyleList.map { _ in [CGPoint]() }
        for (linkIndex, link) in topology.links.enumerated() where link.source < count && link.target < count {
            guard bucketOf[link.source] >= 0 && bucketOf[link.target] >= 0 else { continue }
            if mode == .local && !showsNeighborLinks && frame.distances[link.source] == frame.distances[link.target] { continue }
            let a = positions[link.source], b = positions[link.target]
            if !visible.contains(a) && !visible.contains(b) && !lineCrosses(visible, a, b) { continue }
            if let focusCenter, link.source == focusCenter || link.target == focusCenter {
                highlighted.append(a)
                highlighted.append(b)
                continue
            }
            if linkIndex < linkStyleOf.count, linkStyleOf[linkIndex] >= 0 {
                styledPaths[linkStyleOf[linkIndex]].append(a)
                styledPaths[linkStyleOf[linkIndex]].append(b)
                continue
            }
            bucketPaths[bucketOf[link.source]].append(a)
            bucketPaths[bucketOf[link.source]].append(b)
        }
        let baseAlpha: CGFloat = mode == .local ? 0.5 : (mode == .history ? 0.3 : (mode == .groups ? 0.14 : 0.2))
        let linkAlpha: CGFloat = focus == nil ? baseAlpha : 0.05
        let scale = max(1, abs(context.userSpaceToDeviceSpaceTransform.a))
        // Every plain link and then every node in one software-rasterized image (see `SoftwareRaster`), the links in the
        // order they were stroked before: the color buckets, then the links whose type has a color or a dash. Whatever
        // Core Graphics draws between links and nodes (glowing focus links, a path, arrows) splits it in two images.
        let space = SoftwareRaster.drawingSpace(of: context)
        var raster = SoftwareRaster(bounds: bounds, scale: scale, colorSpace: space)
        var rasterCache = rasterCaches.makeIterator()
        let linkWidth = mode == .local ? lineWidth * 1.4 : lineWidth
        for (bucket, segments) in bucketPaths.enumerated() where !segments.isEmpty {
            let tint = mode == .local || mode == .history ? bucketColors[bucket] : blend(bucketColors[bucket], with: StudioTheme.neutralNode, 0.55)
            let style = raster.addStyle(color: tint.withAlphaComponent(linkAlpha), width: linkWidth)
            for start in stride(from: 0, to: segments.count - 1, by: 2) { raster.add(segments[start], segments[start + 1], style: style) }
        }
        for (index, segments) in styledPaths.enumerated() where !segments.isEmpty {
            let type = linkStyleList[index]
            let color = type.colorHex.flatMap(NodeAppearance.color(from:)) ?? StudioTheme.neutralNode
            let style = raster.addStyle(color: color.withAlphaComponent(focus == nil ? min(1, baseAlpha * 2.5) : 0.08), width: linkWidth,
                                        dash: type.dashed ? (4 * max(0.5, zoom), 3 * max(0.5, zoom)) : nil)
            for start in stride(from: 0, to: segments.count - 1, by: 2) { raster.add(segments[start], segments[start + 1], style: style) }
        }
        let drawsArrows = filters.showArrows && zoom > 0.45
        if !highlighted.isEmpty || highlightedPath.count > 1 || drawsArrows {
            raster.draw(in: context, cache: rasterCache.next())
            raster = SoftwareRaster(bounds: bounds, scale: scale, colorSpace: space)
        }
        if !highlighted.isEmpty, let focusCenter {
            let color = bucketColors[bucketOf[focusCenter]]
            let width = lineWidth * 1.8
            // Blurring the glow costs more than everything else in a frame where nothing moves: it is kept as an image of
            // the area it covers (the links and the blur's reach) until the links move.
            var area = CGRect.null
            for point in highlighted { area = area.union(CGRect(origin: point, size: .zero)) }
            area = area.insetBy(dx: -(width + 16), dy: -(width + 16)).intersection(bounds)
            if !area.isNull {
                glowDrawing.draw(in: context, rect: area, key: GlowKey(segments: highlighted, color: NodeSpriteCache.colorKey(color),
                                                                       width: width)) { context, shadowScale in
                    context.setLineCap(.round)
                    context.setLineWidth(width)
                    context.setStrokeColor(color.withAlphaComponent(0.85).cgColor)
                    // The links of one node all meet at it and do not cross each other elsewhere, so large batches stay
                    // cheap to rasterize, and each batch blurs its glow once instead of once per 24 links.
                    context.setShadow(offset: .zero, blur: 6 * shadowScale, color: color.withAlphaComponent(0.8).cgColor)
                    Self.strokeSegments(highlighted, in: context, batch: 256)
                }
            }
        }
        // A path found between two nodes.
        if highlightedPath.count > 1 {
            let path = CGMutablePath()
            var previous: CGPoint?
            for id in highlightedPath {
                guard let index = topology.indexByID[id], index < count, bucketOf[index] >= 0 else {
                    previous = nil
                    continue
                }
                if let previous {
                    path.move(to: previous)
                    path.addLine(to: positions[index])
                }
                previous = positions[index]
            }
            context.addPath(path)
            context.setLineWidth(lineWidth * 2.6)
            context.setStrokeColor(NSColor.systemYellow.withAlphaComponent(0.95).cgColor)
            context.setShadow(offset: .zero, blur: 8, color: NSColor.systemYellow.withAlphaComponent(0.8).cgColor)
            context.strokePath()
            context.setShadow(offset: .zero, blur: 0, color: nil)
        }
        if drawsArrows {
            drawArrows(context, positions: positions, visibleNodes: screen.visible, visible: visible,
                       focusCenter: focusCenter, lineWidth: lineWidth)
        }

        // Nodes as pre-rendered sprites (halo, glow, core); dimmed nodes first so the focus stays on top.
        let colorKeys = bucketColors.map(NodeSpriteCache.colorKey)
        for pass in focusIndices == nil ? [false] : [true, false] {
            for index in 0..<count where bucketOf[index] >= 0 {
                let point = positions[index]
                let radius = screen.sizes[index] * (mode == .local && frame.distances[index] == 0 ? 1.6 : 1)
                guard visible.insetBy(dx: -radius * 3, dy: -radius * 3).contains(point) else { continue }
                let dimmed = focusIndices.map { !$0.contains(index) } ?? false
                guard dimmed == pass else { continue }
                let bucket = bucketOf[index]
                guard let sprite = sprites.sprite(radius: radius, color: bucketColors[bucket], colorKey: colorKeys[bucket],
                                                  dimmed: dimmed, function: topology.isFunction[index], scale: raster.scale,
                                                  shape: index < shapeOf.count ? shapeOf[index] : .circle) else { continue }
                raster.addSprite(sprite, centeredAt: point)
            }
        }
        raster.draw(in: context, cache: rasterCache.next())
        // Search matches and selection rings.
        for id in model.searchMatches {
            guard let index = topology.indexByID[id], index < count, bucketOf[index] >= 0 else { continue }
            ring(context, at: positions[index], radius: max(1.6, CGFloat(radii[index]) * zoom) + 3.5,
                 color: StudioTheme.vivid(0xFACC15), width: 1.5)
        }
        // The selection survives scrubbing to a time before the node exists; its frame bucket is then -1.
        if let id = model.selectedID, let index = topology.indexByID[id], index < count, bucketOf[index] >= 0 {
            let radius = max(1.6, CGFloat(radii[index]) * zoom)
            ring(context, at: positions[index], radius: radius + 4, color: .white, width: 2)
            ring(context, at: positions[index], radius: radius + 9, color: bucketColors[bucketOf[index]].withAlphaComponent(0.35), width: 1)
        }

        if filters.showLabels || mode == .local {
            var hidden = [Bool](repeating: false, count: bucketOf.count)
            for index in bucketOf.indices where bucketOf[index] < 0 { hidden[index] = true }
            drawLabels(positions: positions, count: count, focus: focusIndices, focusCenter: focusCenter,
                       hidden: hidden, always: mode == .local)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        // What was drawn ahead has the other look's colors.
        sprites.removeAll()
        glowDrawing.removeAll()
        gridDrawing.removeAll()
        needsDisplay = true
    }

    private func drawDotGrid(_ context: CGContext) {
        var spacing = 28 * zoom
        while spacing < 14 { spacing *= 2 }
        while spacing > 56 { spacing /= 2 }
        let startX = offset.x.truncatingRemainder(dividingBy: spacing)
        let startY = offset.y.truncatingRemainder(dividingBy: spacing)
        // Thousands of tiny anti-aliased squares: drawn again only when the view pans or zooms, not when nodes move.
        let bounds = bounds
        gridDrawing.draw(in: context, rect: bounds, key: GridKey(spacing: spacing, start: CGPoint(x: startX, y: startY))) { context, _ in
            let dots = CGMutablePath()
            var x = startX
            while x < bounds.maxX {
                var y = startY
                while y < bounds.maxY {
                    dots.addRect(CGRect(x: x - 0.6, y: y - 0.6, width: 1.2, height: 1.2))
                    y += spacing
                }
                x += spacing
            }
            context.addPath(dots)
            context.setFillColor(StudioTheme.gridDot.cgColor)
            context.fillPath()
        }
    }

    private func drawArrows(_ context: CGContext, positions: [NSPoint], visibleNodes: [Bool], visible: NSRect,
                            focusCenter: Int?, lineWidth: CGFloat) {
        let path = CGMutablePath()
        let size = max(3, 4 * sqrt(zoom)) + lineWidth
        for link in topology.links {
            guard positions.indices.contains(link.source), positions.indices.contains(link.target),
                  visibleNodes[link.source], visibleNodes[link.target] else { continue }
            let a = positions[link.source], b = positions[link.target]
            guard visible.contains(b) else { continue }
            let dx = b.x - a.x, dy = b.y - a.y
            let length = hypot(dx, dy)
            let radius = max(1.6, CGFloat(radii[link.target]) * zoom)
            guard length > radius + size * 2 else { continue }
            let ux = dx / length, uy = dy / length
            let tip = CGPoint(x: b.x - ux * (radius + 1), y: b.y - uy * (radius + 1))
            path.move(to: tip)
            path.addLine(to: CGPoint(x: tip.x - ux * size - uy * size * 0.5, y: tip.y - uy * size + ux * size * 0.5))
            path.addLine(to: CGPoint(x: tip.x - ux * size + uy * size * 0.5, y: tip.y - uy * size - ux * size * 0.5))
            path.closeSubpath()
        }
        context.addPath(path)
        context.setFillColor(StudioTheme.neutralNode.withAlphaComponent(focusCenter == nil ? 0.5 : 0.15).cgColor)
        context.fillPath()
    }

    private var labelOrder: [Int] = []
    private var labelOrderRadii: [Double] = []

    private func drawLabels(positions: [NSPoint], count: Int, focus: Set<Int>?, focusCenter: Int?, hidden: [Bool], always: Bool) {
        let zoomFade = min(1, max(0, (zoom - 0.55) / 0.5))
        var drawn = 0
        var occupied: [NSRect] = []
        let selectedIndex = model.selectedID.flatMap { topology.indexByID[$0] }
        // Highest priority first: hovered/selected node, then the largest hubs; overlapping labels are skipped. The
        // order by size is sorted only when the radii change, not every frame.
        if labelOrderRadii != radii || labelOrder.count != count {
            labelOrderRadii = radii
            labelOrder = (0..<count).sorted { radii[$0] != radii[$1] ? radii[$0] > radii[$1] : $0 < $1 }
        }
        var first: [Int] = []
        for index in [focusCenter, selectedIndex] { if let index, index < count { first.append(index) } }
        var order = first
        order.reserveCapacity(count)
        for index in labelOrder where !first.contains(index) { order.append(index) }
        for index in order where !hidden[index] {
            let point = positions[index]
            guard bounds.contains(point) else { continue }
            let radius = max(1.6, CGFloat(radii[index]) * zoom)
            let inFocus = focus?.contains(index) ?? false
            let isHub = radius >= 9
            var alpha: CGFloat
            if index == focusCenter || topology.ids[index] == model.selectedID {
                alpha = 1
            } else if focus != nil {
                alpha = inFocus ? 0.9 : 0
            } else if always {
                alpha = 0.85
            } else {
                alpha = isHub ? max(0.75, zoomFade) : zoomFade * 0.85
            }
            guard alpha > 0.02, drawn < 220 else { continue }
            let emphasized = index == focusCenter || inFocus
            let attributes: [NSAttributedString.Key: Any] = [
                .font: StudioTheme.font(emphasized || isHub ? 11.5 : 10.5, emphasized ? .semibold : .medium),
                .foregroundColor: (emphasized ? StudioTheme.textPrimary : StudioTheme.textSecondary).withAlphaComponent(alpha),
            ]
            let text = topology.titles[index] as NSString
            let size = text.size(withAttributes: attributes)
            let frame = NSRect(x: point.x - size.width / 2, y: point.y + radius + 4, width: size.width, height: size.height)
            if occupied.contains(where: { $0.insetBy(dx: -3, dy: -1).intersects(frame) }) { continue }
            occupied.append(frame)
            drawn += 1
            if emphasized || index == selectedIndex {
                let plate = NSBezierPath(roundedRect: frame.insetBy(dx: -5, dy: -1.5), xRadius: 5, yRadius: 5)
                StudioTheme.canvas.withAlphaComponent(0.72 * alpha).setFill()
                plate.fill()
            }
            text.draw(at: frame.origin, withAttributes: attributes)
        }
    }

    func ring(_ context: CGContext, at point: NSPoint, radius: CGFloat, color: NSColor, width: CGFloat) {
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(width)
        context.strokeEllipse(in: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2))
    }

    func lineCrosses(_ rect: NSRect, _ a: NSPoint, _ b: NSPoint) -> Bool {
        !(max(a.x, b.x) < rect.minX || min(a.x, b.x) > rect.maxX || max(a.y, b.y) < rect.minY || min(a.y, b.y) > rect.maxY)
    }

    func blend(_ color: NSColor, with other: NSColor, _ amount: CGFloat) -> NSColor {
        color.usingColorSpace(.sRGB)?.blended(withFraction: amount, of: other.usingColorSpace(.sRGB) ?? other) ?? color
    }

    // MARK: Chrome

    private func buildChrome() {
        emptyLabel.font = StudioTheme.font(14, .medium)
        emptyLabel.textColor = StudioTheme.textTertiary
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(emptyLabel)

        // Zoom controls (bottom left).
        zoomColumn.orientation = .vertical
        zoomColumn.spacing = 0
        zoomColumn.edgeInsets = NSEdgeInsets(top: 3, left: 3, bottom: 3, right: 3)
        StudioTheme.stylePanel(zoomColumn, radius: 9)
        for (symbol, label, action) in [("plus", "Zoom in", #selector(zoomInTapped)), ("minus", "Zoom out", #selector(zoomOutTapped)),
                                        ("arrow.up.left.and.arrow.down.right", "Fit graph", #selector(fitTapped))] {
            zoomColumn.addArrangedSubview(ForceGraphIconButton(symbol: symbol, label: label, target: self, action: action))
        }

        // Live stats (bottom center).
        statsLabel.font = StudioTheme.mono(10.5, .medium)
        statsLabel.textColor = StudioTheme.textTertiary
        statsLabel.lineBreakMode = .byTruncatingMiddle
        statsLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        for view in [zoomColumn, statsLabel] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            emptyLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            zoomColumn.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            zoomColumn.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
            statsLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            statsLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
            statsLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -StudioBottomBar.clearance),
        ])
        buildModeChrome()
    }

    // MARK: Options API (used by the graph options popover and the command palette)

    func setFilter(_ key: WritableKeyPath<ForceGraphFilters, Bool>, to value: Bool) {
        var filters = model.filters
        guard filters[keyPath: key] != value else { return }
        filters[keyPath: key] = value
        model.filters = filters
        syncTopology(previous: currentPositions())
        onOptionsChanged?()
    }

    func setGroup(_ name: String, hidden: Bool) {
        var groups = model.hiddenGroups
        if hidden { groups.insert(name) } else { groups.remove(name) }
        guard groups != model.hiddenGroups else { return }
        model.hiddenGroups = groups
        groupsDidChange()
        onGroupsChanged?()
    }

    func setSetting(_ key: WritableKeyPath<ForceGraphSettings, Double>, to value: Double) {
        var settings = model.settings
        guard settings[keyPath: key] != value else { return }
        settings[keyPath: key] = value
        model.settings = settings
        radii = model.radii
        if key != \ForceGraphSettings.nodeSize && key != \ForceGraphSettings.lineThickness {
            simulation.reheat(0.35)
            updateAnimation()
        }
        updateStats()
        needsDisplay = true
    }

    /// Restores the default forces and display settings; the mode-driven group separation is kept.
    func resetSettings() {
        model.settings = ForceGraphSettings(separateGroups: model.settings.separateGroups)
        radii = model.radii
        simulation.reheat(0.5)
        updateAnimation()
        needsDisplay = true
        onOptionsChanged?()
    }

    func reheat() {
        simulation.reheat(1)
        needsInitialFit = true
        updateAnimation()
    }

    @objc private func zoomInTapped() { setZoom(zoom * 1.25) }
    @objc private func zoomOutTapped() { setZoom(zoom / 1.25) }
    @objc private func fitTapped() { fitAll() }

    override func layout() {
        super.layout()
        if needsInitialFit && simulation.count > 0 && bounds.width > 100 && (!animates || !simulation.isActive) {
            fitAll()
            needsInitialFit = false
        }
    }
}

// MARK: - Chrome components

/// A collapsible floating panel with a title row and stacked sections.
@MainActor
final class ForceGraphPanel: NSView {
    private let content = NSStackView()
    private let chevron = NSImageView()
    private(set) var isCollapsed = false

    init(title: String, symbol: String) {
        super.init(frame: .zero)
        StudioTheme.stylePanel(self)
        let header = NSButton(title: "", target: nil, action: nil)
        header.isBordered = false
        header.target = self
        header.action = #selector(toggle)
        header.translatesAutoresizingMaskIntoConstraints = false
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold)) ?? NSImage())
        icon.contentTintColor = StudioTheme.textSecondary
        let label = StudioTheme.label(title, size: 12.5, weight: .semibold)
        chevron.contentTintColor = StudioTheme.textTertiary
        let row = NSStackView(views: [icon, label, NSView(), chevron])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 7
        row.translatesAutoresizingMaskIntoConstraints = false
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 12
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        addSubview(header)
        addSubview(content)
        let bottom = content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12)
        bottom.priority = .defaultHigh
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            row.heightAnchor.constraint(equalToConstant: 18),
            header.topAnchor.constraint(equalTo: topAnchor),
            header.leadingAnchor.constraint(equalTo: leadingAnchor),
            header.trailingAnchor.constraint(equalTo: trailingAnchor),
            header.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: 8),
            content.topAnchor.constraint(equalTo: row.bottomAnchor, constant: 12),
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            bottom,
        ])
        collapsedBottom = row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10)
        setAccessibilityLabel(title)
        updateChevron()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var collapsedBottom: NSLayoutConstraint?

    func addSection(_ title: String) -> NSStackView {
        let section = NSStackView()
        section.orientation = .vertical
        section.alignment = .leading
        section.spacing = 6
        section.addArrangedSubview(StudioTheme.sectionLabel(title))
        content.addArrangedSubview(section)
        section.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        return section
    }

    func setCollapsed(_ collapsed: Bool) {
        isCollapsed = collapsed
        content.isHidden = collapsed
        collapsedBottom?.isActive = collapsed
        updateChevron()
    }

    @objc private func toggle() { setCollapsed(!isCollapsed) }

    private func updateChevron() {
        chevron.image = NSImage(systemSymbolName: isCollapsed ? "chevron.down" : "chevron.up", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .bold))
    }
}

/// One clickable legend row: color dot, group name and node count.
@MainActor
final class ForceGraphGroupRow: NSButton {
    let name: String
    let count: Int
    private let dot = NSView()
    private let color: NSColor
    private let nameLabel: NSTextField
    var isOn: Bool { didSet { refresh() } }

    init(name: String, count: Int, color: NSColor, enabled: Bool, target: AnyObject, action: Selector) {
        self.name = name
        self.count = count
        self.color = color
        self.isOn = enabled
        nameLabel = StudioTheme.label(name, size: 12)
        super.init(frame: .zero)
        title = ""
        isBordered = false
        self.target = target
        self.action = action
        toolTip = "Show or hide \(name)"
        setAccessibilityLabel(name)
        wantsLayer = true
        layer?.cornerRadius = 6
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 4.5
        let countLabel = StudioTheme.label("\(count)", size: 11, color: StudioTheme.textTertiary)
        countLabel.font = StudioTheme.mono(10.5)
        for view in [dot, nameLabel, countLabel] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 20),
            dot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            dot.centerYAnchor.constraint(equalTo: centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 9),
            dot.heightAnchor.constraint(equalToConstant: 9),
            nameLabel.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 8),
            nameLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: countLabel.leadingAnchor, constant: -6),
            countLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            countLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func refresh() {
        dot.layer?.backgroundColor = (isOn ? color : color.withAlphaComponent(0.2)).themed
        dot.shadow = isOn ? {
            let glow = NSShadow()
            glow.shadowColor = color
            glow.shadowBlurRadius = 5
            return glow
        }() : nil
        nameLabel.textColor = isOn ? StudioTheme.textPrimary : StudioTheme.textTertiary
    }
}

@MainActor
final class ForceGraphIconButton: StudioTitlebarButton {
    init(symbol: String, label: String, target: AnyObject, action: Selector) {
        super.init(frame: .zero)
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
        toolTip = label
        setAccessibilityLabel(label)
        layer?.cornerRadius = 6
        self.target = target
        self.action = action
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 28).isActive = true
        heightAnchor.constraint(equalToConstant: 28).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

@MainActor
final class ForceGraphPill: StudioTitlebarButton {
    init(title: String, symbol: String, target: AnyObject, action: Selector) {
        super.init(frame: .zero)
        self.title = title
        font = StudioTheme.font(11.5, .medium)
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        imagePosition = .imageLeading
        imageHugsTitle = true
        layer?.cornerRadius = 6
        layer?.backgroundColor = StudioTheme.control.themed
        self.target = target
        self.action = action
        heightAnchor.constraint(equalToConstant: 24).isActive = true
        widthAnchor.constraint(greaterThanOrEqualToConstant: 76).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

extension ForceGraphView {
    /// The key of a directed link in per-link style tables.
    nonisolated static func linkKey(_ from: String, _ to: String) -> String { from + "\u{0}" + to }
}
