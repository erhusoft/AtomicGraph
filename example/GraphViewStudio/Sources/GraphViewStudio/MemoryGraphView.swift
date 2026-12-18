import AppKit
import QuartzCore

/// An Xcode-style memory graph: the focused node in the middle, callers in columns to the left, callees to the right,
/// curved references between them and IN / OUT / SEL badges. Clicking a node moves the focus to it.
@MainActor
final class MemoryGraphView: NSView {
    let model = MemoryGraphModel()
    var onNodeSelected: ((String?) -> Void)?
    /// Color for a module (shared with the force graph so every view agrees).
    var colorForNode: ((CallMapNode) -> NSColor)? {
        didSet { cardDrawing.removeAll(); cardCache.removeAll(); needsDisplay = true }
    }
    var animates = true {
        didSet { if !animates { finishTransition() } }
    }
    let cardCache = MemoryGraphCardCache()
    private let cardDrawing = SoftwareRasterCache()
    private let referenceDrawing = SoftwareRasterCache()

    private(set) var zoom: CGFloat = 1
    private(set) var offset = NSPoint.zero {
        didSet { if offset != oldValue { onViewportChanged?() } }
    }
    /// The view or its nodes moved: anything placed over a node must follow it.
    var onViewportChanged: (() -> Void)?
    private var nodesByID: [String: CallMapNode] = [:]
    private var current = MemoryGraphLayout()
    private var targets: [String: CGPoint] = [:]
    private var shown: [String: CGPoint] = [:]
    private var transitionStart: [String: CGPoint] = [:]
    private var transitionProgress: CGFloat = 1
    private(set) var transitionStartedAt: CFTimeInterval = 0
    static let transitionDuration: CFTimeInterval = 1.0 / 3.0
    var isTransitioning: Bool { transitionProgress < 1 }
    private var displayLinkHandle: CADisplayLink?
    private var hoveredID: String?
    private var hoverNeighbors: Set<String> = []
    private var showsLabels = true
    private var drag: (start: NSPoint, origin: NSPoint, moved: Bool)?

    private let columnStep: CGFloat = 290
    private let rowStep: CGFloat = 118
    private let tile: CGFloat = 58
    private let nameSize = NSSize(width: 210, height: 24)

    private let panel = ForceGraphPanel(title: "Memory Graph", symbol: "memorychip")
    private let depthLabel = NSTextField(labelWithString: "Depth 1")
    /// How many references away from the selection, like the Local graph's neighborhood slider.
    let depthSlider = NSSlider()
    private let emptyLabel = NSTextField(labelWithString: "Select a node to inspect what references it and what it references")
    private let statsLabel = NSTextField(labelWithString: "")

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = StudioTheme.canvas.themed
        // Since macOS 14 views may draw outside their bounds; the canvas fill must not paint over the toolbar above.
        clipsToBounds = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil))
        buildChrome()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: Data

    func setGraph(nodes: [CallMapNode], edges: [CallMapEdge]) {
        cardDrawing.removeAll()
        referenceDrawing.removeAll()
        cardCache.removeAll()
        nodesByID = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        model.setGraph(nodes: nodes, edges: edges)
        relayout(animated: false)
    }

    func focus(_ id: String?) {
        guard id != model.focusID else { return }
        model.focusID = id
        relayout(animated: animates && window != nil)
    }

    private func relayout(animated: Bool) {
        current = model.layout
        var next: [String: CGPoint] = [:]
        for column in current.columns {
            let x = CGFloat(column.index) * columnStep
            let top = -CGFloat(column.ids.count - 1) * rowStep / 2
            for (row, id) in column.ids.enumerated() {
                next[id] = CGPoint(x: x, y: top + CGFloat(row) * rowStep)
            }
        }
        // Nodes that stay keep their place as the start of the transition; new ones grow from the focus.
        let origin = current.focus.flatMap { shown[$0] } ?? .zero
        transitionStart = next.mapValues { _ in origin }
        for (id, point) in shown where next[id] != nil { transitionStart[id] = point }
        targets = next
        if let hoveredID, next[hoveredID] == nil { self.hoveredID = nil }
        updateHoverNeighbors()
        emptyLabel.isHidden = current.focus != nil
        depthLabel.stringValue = Self.depthTitle(model.depth)
        let callers = current.roles.values.filter { $0 == .incoming || $0 == .both }.count
        let callees = current.roles.values.filter { $0 == .outgoing || $0 == .both }.count
        statsLabel.stringValue = current.focus == nil ? "" :
            "\(callers) callers  ·  \(callees) callees  ·  \(current.links.count) references  ·  AttributeGraph \(model.graph.counter(for: .nodes)) attrs / \(model.graph.counter(for: .updates)) updates"
        if animated {
            transitionProgress = 0
            transitionStartedAt = CACurrentMediaTime()
            shown = transitionStart
            startAnimation()
        } else {
            finishTransition()
        }
        if current.focus != nil && (!animated || bounds.width > 0) { fitAll(animatedTargets: true) }
        needsDisplay = true
    }

    // MARK: Animation

    private func startAnimation() {
        guard animates, window != nil, !isHiddenOrHasHiddenAncestor else { finishTransition(); return }
        if displayLinkHandle == nil {
            let link = displayLink(target: self, selector: #selector(step(_:)))
            link.add(to: .main, forMode: .common)
            displayLinkHandle = link
        }
        displayLinkHandle?.isPaused = false
    }

    @objc private func step(_ link: CADisplayLink) {
        advanceTransition(at: CACurrentMediaTime())
    }

    /// Advances by elapsed time, so a missed display frame does not lengthen the transition.
    func advanceTransition(at time: CFTimeInterval) {
        guard isTransitioning else { return }
        transitionProgress = CGFloat(min(1, max(0, (time - transitionStartedAt) / Self.transitionDuration)))
        let t = transitionProgress
        let eased = t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
        var next: [String: CGPoint] = [:]
        next.reserveCapacity(targets.count)
        for (id, target) in targets {
            let start = transitionStart[id] ?? target
            next[id] = CGPoint(x: start.x + (target.x - start.x) * eased, y: start.y + (target.y - start.y) * eased)
        }
        shown = next
        if transitionProgress >= 1 { displayLinkHandle?.isPaused = true }
        needsDisplay = true
        onViewportChanged?()
    }

    private func finishTransition() {
        transitionProgress = 1
        shown = targets
        displayLinkHandle?.isPaused = true
        needsDisplay = true
    }

    override func viewDidHide() {
        super.viewDidHide()
        finishTransition()
        cardDrawing.removeAll()
        referenceDrawing.removeAll()
        cardCache.removeAll()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            finishTransition()
            displayLinkHandle?.invalidate()
            displayLinkHandle = nil
            cardDrawing.removeAll()
            referenceDrawing.removeAll()
            cardCache.removeAll()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        cardCache.removeAll()
        cardDrawing.removeAll()
        referenceDrawing.removeAll()
        needsDisplay = true
    }

    // MARK: Geometry

    private func toView(_ point: CGPoint) -> NSPoint {
        NSPoint(x: point.x * zoom + offset.x, y: point.y * zoom + offset.y)
    }

    private func toWorld(_ point: NSPoint) -> CGPoint {
        CGPoint(x: (point.x - offset.x) / zoom, y: (point.y - offset.y) / zoom)
    }

    func viewPoint(forNode id: String) -> NSPoint? { shown[id].map(toView) }

    func nodeID(at point: NSPoint) -> String? {
        let world = toWorld(point)
        for (id, center) in shown {
            let tileRect = CGRect(x: center.x - tile / 2, y: center.y - tile / 2, width: tile, height: tile)
            let nameRect = CGRect(x: center.x - nameSize.width / 2, y: center.y + tile / 2 + 8,
                                  width: nameSize.width, height: nameSize.height)
            if tileRect.insetBy(dx: -4, dy: -4).contains(world) || nameRect.contains(world) { return id }
        }
        return nil
    }

    /// Width on the trailing side that an overlay covers, such as the docked detail card; Fit keeps the graph clear of it.
    var trailingInset: CGFloat = 0

    func fitAll(animatedTargets: Bool = false) {
        let points = Array((animatedTargets ? targets : shown).values)
        guard !points.isEmpty, bounds.width > 50, bounds.height > 50 else { return }
        let minX = points.map(\.x).min()! - nameSize.width / 2 - 20, maxX = points.map(\.x).max()! + nameSize.width / 2 + 20
        let minY = points.map(\.y).min()! - tile / 2 - 60, maxY = points.map(\.y).max()! + tile / 2 + 50
        // Keep clear of the floating panel on the left when there is room for it.
        // The trailing overlay (the docked detail card) covers the full height, so it is always kept clear when there
        // is room; the panel covers only the top-left corner, so it is kept clear only when that leaves a wide area.
        let trailing = bounds.width - trailingInset > 300 ? trailingInset : 0
        var left: CGFloat = panel.isHidden || bounds.width < 700 ? 30 : panel.frame.maxX + 14
        if bounds.width - left - 30 - trailing < (bounds.width - trailing) * 0.55 { left = 30 }
        let area = NSRect(x: left, y: 20, width: max(100, bounds.width - left - 30 - trailing), height: bounds.height - 90)
        let scale = min(area.width / (maxX - minX), area.height / (maxY - minY))
        zoom = max(0.05, min(1.15, scale))
        offset = NSPoint(x: area.midX - (minX + maxX) / 2 * zoom, y: area.midY + 20 - (minY + maxY) / 2 * zoom)
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        if current.focus != nil && zoom == 1 && offset == .zero { fitAll(animatedTargets: true) }
    }

    // MARK: Interaction

    func click(at point: NSPoint) {
        guard let id = nodeID(at: point) else { return }
        focus(id)
        onNodeSelected?(id)
    }

    override func mouseMoved(with event: NSEvent) {
        let id = nodeID(at: convert(event.locationInWindow, from: nil))
        if id != hoveredID {
            hoveredID = id
            updateHoverNeighbors()
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        drag = (convert(event.locationInWindow, from: nil), offset, false)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let current = drag else { return }
        let point = convert(event.locationInWindow, from: nil)
        offset = NSPoint(x: current.origin.x + point.x - current.start.x, y: current.origin.y + point.y - current.start.y)
        drag?.moved = true
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if let current = drag, !current.moved { click(at: convert(event.locationInWindow, from: nil)) }
        drag = nil
    }

    override func scrollWheel(with event: NSEvent) {
        if event.hasPreciseScrollingDeltas && !event.modifierFlags.contains(.command) {
            offset.x += event.scrollingDeltaX
            offset.y += event.scrollingDeltaY
            needsDisplay = true
        } else {
            setZoom(zoom * (1 + event.scrollingDeltaY * 0.02), around: convert(event.locationInWindow, from: nil))
        }
    }

    override func magnify(with event: NSEvent) {
        setZoom(zoom * (1 + event.magnification), around: convert(event.locationInWindow, from: nil))
    }

    func setZoom(_ value: CGFloat, around point: NSPoint? = nil) {
        let anchor = point ?? NSPoint(x: bounds.midX, y: bounds.midY)
        let world = toWorld(anchor)
        zoom = max(0.05, min(3, value))
        offset = NSPoint(x: anchor.x - world.x * zoom, y: anchor.y - world.y * zoom)
        needsDisplay = true
    }

    // MARK: Drawing

    private let incomingColor = StudioTheme.vivid(0x5AB8F0)
    private let outgoingColor = StudioTheme.vivid(0x6EE07A)

    private func color(for id: String) -> NSColor {
        guard let node = nodesByID[id] else { return StudioTheme.neutralNode }
        return colorForNode?(node) ?? node.color
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        StudioTheme.canvas.setFill()
        dirtyRect.intersection(bounds).fill()
        drawGrid(context)
        guard let focus = current.focus else { return }
        drawColumnHeaders(focus: focus)
        let hovered = hoveredID
        let scale = max(1, abs(context.userSpaceToDeviceSpaceTransform.a))
        let space = SoftwareRaster.drawingSpace(of: context)
        var references = SoftwareRaster(bounds: bounds, scale: scale, colorSpace: space)
        var labels: [(text: String, center: CGPoint, color: NSColor)] = []
        for link in current.links {
            guard let a = shown[link.from], let b = shown[link.to] else { continue }
            let touchesFocus = link.from == focus || link.to == focus
            let touchesHover = hovered.map { link.from == $0 || link.to == $0 } ?? false
            let incomingSide = (current.roles[link.from] == .incoming || current.roles[link.from] == .both) && link.to != focus
                || link.to == focus
            let color = incomingSide ? incomingColor : outgoingColor
            let alpha: CGFloat = touchesHover ? 0.95 : (touchesFocus ? 0.8 : (hovered == nil ? 0.32 : 0.12))
            drawReference(into: &references, labels: &labels, from: a, to: b, color: color.withAlphaComponent(alpha),
                          width: touchesFocus || touchesHover ? 1.8 : 1.1,
                          label: showsLabels && (touchesFocus || touchesHover) && !link.label.isEmpty ? link.label : nil)
        }
        references.draw(in: context, cache: referenceDrawing)
        for label in labels { drawPill(label.text, at: label.center, color: label.color, fill: StudioTheme.canvas) }
        var cards = SoftwareRaster(bounds: bounds, scale: scale, colorSpace: space)
        var overflows: [(text: String, center: CGPoint)] = []
        let normalBounds = cardBounds(role: .both), focusBounds = cardBounds(role: .focus)
        for column in current.columns {
            for id in column.ids {
                guard let center = shown[id] else { continue }
                let role = current.roles[id] ?? .outgoing
                let origin = toView(center)
                let cardBounds = role == .focus ? focusBounds : normalBounds
                guard cardBounds.offsetBy(dx: origin.x, dy: origin.y).intersects(bounds) else { continue }
                let dimmed = hovered != nil && hovered != id && !hoverNeighbors.contains(id)
                let accent = color(for: id)
                let key = MemoryGraphCardCache.Key(role: role, dimmed: dimmed, zoom: zoom, color: NodeSpriteCache.colorKey(accent))
                cardCache.append(to: &cards, in: context, id: id, key: key, bounds: cardBounds, at: origin) { context, shadowScale in
                    self.drawCard(context, id: id, origin: .zero, role: role, dimmed: dimmed, accent: accent, shadowScale: shadowScale)
                }
            }
            if column.overflow > 0, let last = column.ids.last, let point = shown[last] {
                overflows.append(("+\(column.overflow) more", toView(CGPoint(x: point.x, y: point.y + rowStep * 0.78))))
            }
        }
        cards.draw(in: context, cache: cardDrawing)
        for overflow in overflows { drawPill(overflow.text, at: overflow.center, color: StudioTheme.textTertiary, fill: StudioTheme.node) }
    }

    private func updateHoverNeighbors() {
        hoverNeighbors.removeAll(keepingCapacity: true)
        guard let hoveredID else { return }
        for link in current.links {
            if link.from == hoveredID { hoverNeighbors.insert(link.to) }
            if link.to == hoveredID { hoverNeighbors.insert(link.from) }
        }
    }

    private func drawGrid(_ context: CGContext) {
        var spacing = 26 * zoom
        while spacing < 14 { spacing *= 2 }
        let dots = CGMutablePath()
        var x = offset.x.truncatingRemainder(dividingBy: spacing)
        while x < bounds.maxX {
            var y = offset.y.truncatingRemainder(dividingBy: spacing)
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

    private func drawColumnHeaders(focus: String) {
        for column in current.columns {
            guard let first = column.ids.first, let top = shown[first] else { continue }
            let title: String
            let color: NSColor
            switch column.index {
            case 0:
                title = (nodesByID[focus]?.moduleName ?? "Selected").uppercased()
                color = self.color(for: focus)
            case ..<0:
                title = column.index == -1 ? "REFERENCED BY" : "REFERENCED BY · \(-column.index)"
                color = incomingColor
            default:
                title = column.index == 1 ? "REFERENCES" : "REFERENCES · \(column.index)"
                color = outgoingColor
            }
            let center = toView(CGPoint(x: top.x, y: top.y - tile / 2 - 42))
            let attributes: [NSAttributedString.Key: Any] = [
                .font: StudioTheme.font(10.5 * max(0.75, min(1.1, zoom)), .bold), .foregroundColor: color,
                .kern: 1.1,
            ]
            let text = title as NSString
            let size = text.size(withAttributes: attributes)
            let width = max(size.width + 36, 180 * zoom)
            let rect = NSRect(x: center.x - width / 2, y: center.y - 13, width: width, height: 26)
            let path = NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7)
            color.withAlphaComponent(0.13).setFill()
            path.fill()
            color.withAlphaComponent(0.55).setStroke()
            path.lineWidth = 1
            path.stroke()
            text.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2), withAttributes: attributes)
        }
    }

    private func drawReference(into raster: inout SoftwareRaster, labels: inout [(text: String, center: CGPoint, color: NSColor)],
                               from a: CGPoint, to b: CGPoint, color: NSColor, width: CGFloat, label: String?) {
        let forward = b.x > a.x + 1
        let start = toView(CGPoint(x: a.x + (forward ? tile / 2 : 0), y: a.y + (forward ? 0 : tile / 2)))
        let end = toView(CGPoint(x: b.x - (forward ? tile / 2 + 4 : 0), y: b.y - (forward ? 0 : tile / 2 + 4)))
        let c1: CGPoint, c2: CGPoint
        if forward {
            let dx = max(40, (end.x - start.x) * 0.5)
            c1 = CGPoint(x: start.x + dx, y: start.y)
            c2 = CGPoint(x: end.x - dx, y: end.y)
        } else {
            let bend = 90 * zoom
            c1 = CGPoint(x: start.x + bend, y: start.y + bend * 0.6)
            c2 = CGPoint(x: end.x + bend, y: end.y - bend * 0.6)
        }
        let curve = MemoryReferenceCurve(start: start, control1: c1, control2: c2, end: end)
        if let label { labels.append((label, curve.midpoint, color.withAlphaComponent(1))) }
        guard curve.bounds.insetBy(dx: -8, dy: -8).intersects(bounds) else { return }
        let points = curve.flattened(tolerance: 0.25 / raster.scale)
        let style = raster.addStyle(color: color, width: width)
        for index in 1..<points.count { raster.add(points[index - 1], points[index], style: style) }
        // Arrowhead along the final tangent.
        let angle = atan2(end.y - c2.y, end.x - c2.x)
        let size: CGFloat = 7
        raster.addFill([end, CGPoint(x: end.x - cos(angle - 0.45) * size, y: end.y - sin(angle - 0.45) * size),
                        CGPoint(x: end.x - cos(angle + 0.45) * size, y: end.y - sin(angle + 0.45) * size)], color: color)
    }

    private func drawPill(_ text: String, at center: NSPoint, color: NSColor, fill: NSColor) {
        let attributes: [NSAttributedString.Key: Any] = [.font: StudioTheme.mono(10.5, .medium), .foregroundColor: color]
        let string = text as NSString
        let size = string.size(withAttributes: attributes)
        let rect = NSRect(x: center.x - size.width / 2 - 8, y: center.y - 10, width: size.width + 16, height: 20)
        let path = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
        fill.withAlphaComponent(0.92).setFill()
        path.fill()
        color.withAlphaComponent(0.6).setStroke()
        path.lineWidth = 1
        path.stroke()
        string.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2), withAttributes: attributes)
    }

    /// Local drawing bounds include the unscaled badge and the full blurred shadow at small zoom levels.
    private func cardBounds(role: MemoryGraphRole) -> CGRect {
        let side = tile * zoom * (role == .focus ? 1.1 : 1)
        let card = CGRect(x: -side / 2, y: -side / 2, width: side, height: side)
        let glow = card.insetBy(dx: role == .focus ? -44 : -20, dy: role == .focus ? -44 : -20)
        let plate = CGRect(x: -nameSize.width * zoom / 2, y: side / 2 + 8 * zoom,
                           width: nameSize.width * zoom, height: nameSize.height * zoom)
        let badgeWidth = ("IN·OUT" as NSString).size(withAttributes: [.font: StudioTheme.font(8.5 * max(0.8, zoom), .heavy)]).width
        let badge = CGRect(x: side / 2 - badgeWidth / 2 - 12, y: -side / 2 - 8, width: badgeWidth + 10, height: 17)
        return glow.union(plate).union(badge).insetBy(dx: -2, dy: -2)
    }

    private func drawCard(_ context: CGContext, id: String, origin: CGPoint, role: MemoryGraphRole, dimmed: Bool,
                          accent: NSColor, shadowScale: CGFloat) {
        let isFocus = role == .focus
        let alpha: CGFloat = dimmed ? 0.3 : 1
        let side = tile * zoom * (isFocus ? 1.1 : 1)
        let rect = NSRect(x: origin.x - side / 2, y: origin.y - side / 2, width: side, height: side)
        let tilePath = NSBezierPath(roundedRect: rect, xRadius: 14 * zoom, yRadius: 14 * zoom)
        context.saveGState()
        if !dimmed {
            context.setShadow(offset: .zero, blur: (isFocus ? 22 : 10) * shadowScale,
                              color: accent.withAlphaComponent(isFocus ? 0.7 : 0.35).cgColor)
        }
        let background = (accent.usingColorSpace(.sRGB) ?? accent)
            .blended(withFraction: isFocus ? 0.35 : 0.62, of: StudioTheme.canvas.usingColorSpace(.sRGB) ?? StudioTheme.canvas) ?? accent
        background.withAlphaComponent(alpha).setFill()
        tilePath.fill()
        context.restoreGState()
        (isFocus ? StudioTheme.ink : accent).withAlphaComponent((isFocus ? 0.95 : 0.7) * alpha).setStroke()
        tilePath.lineWidth = isFocus ? 2.5 : 1.2
        tilePath.stroke()
        let symbol = nodesByID[id]?.sfSymbolName ?? "cube.fill"
        if let image = cardCache.symbol(named: symbol, pointSize: side * 0.38,
                                        color: isFocus ? .white : accent.withAlphaComponent(alpha), scale: shadowScale) {
            let size = image.size
            image.draw(in: NSRect(x: origin.x - size.width / 2, y: origin.y - size.height / 2, width: size.width, height: size.height))
        }
        // Badge.
        let badgeText: String
        let badgeColor: NSColor
        switch role {
        case .focus: (badgeText, badgeColor) = ("SEL", outgoingColor)
        case .incoming: (badgeText, badgeColor) = ("IN", incomingColor)
        case .outgoing: (badgeText, badgeColor) = ("OUT", outgoingColor)
        case .both: (badgeText, badgeColor) = ("IN·OUT", StudioTheme.vivid(0xFACC15))
        }
        let badgeAttributes: [NSAttributedString.Key: Any] = [.font: StudioTheme.font(8.5 * max(0.8, zoom), .heavy),
                                                              .foregroundColor: NSColor.black.withAlphaComponent(0.85 * alpha)]
        let badge = badgeText as NSString
        let badgeSize = badge.size(withAttributes: badgeAttributes)
        let badgeRect = NSRect(x: rect.maxX - badgeSize.width / 2 - 12, y: rect.minY - 7, width: badgeSize.width + 10, height: 15)
        badgeColor.withAlphaComponent(alpha).setFill()
        NSBezierPath(roundedRect: badgeRect, xRadius: 7.5, yRadius: 7.5).fill()
        badge.draw(at: NSPoint(x: badgeRect.midX - badgeSize.width / 2, y: badgeRect.midY - badgeSize.height / 2), withAttributes: badgeAttributes)
        // Name plate.
        let plate = NSRect(x: origin.x - nameSize.width * zoom / 2, y: rect.maxY + 8 * zoom,
                           width: nameSize.width * zoom, height: nameSize.height * zoom)
        let platePath = NSBezierPath(roundedRect: plate, xRadius: 6 * zoom, yRadius: 6 * zoom)
        StudioTheme.node.withAlphaComponent(0.95 * alpha).setFill()
        platePath.fill()
        accent.withAlphaComponent((isFocus ? 0.85 : 0.45) * alpha).setStroke()
        platePath.lineWidth = isFocus ? 1.5 : 1
        platePath.stroke()
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingMiddle
        let nameAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 11.5 * zoom, weight: .semibold),
            .foregroundColor: StudioTheme.textPrimary.withAlphaComponent(alpha), .paragraphStyle: paragraph,
        ]
        let title = (nodesByID[id]?.title ?? id) as NSString
        let height = title.size(withAttributes: nameAttributes).height
        title.draw(in: NSRect(x: plate.minX + 6, y: plate.midY - height / 2, width: plate.width - 12, height: height),
                   withAttributes: nameAttributes)
    }

    // MARK: Chrome

    private func buildChrome() {
        let section = panel.addSection("Depth")
        depthLabel.font = StudioTheme.mono(11.5, .medium)
        depthLabel.textColor = StudioTheme.textSecondary
        depthSlider.minValue = 1
        // 1 to 4 levels, then a last step that shows the whole chain.
        depthSlider.maxValue = Double(Self.allDepthStep)
        depthSlider.numberOfTickMarks = Self.allDepthStep
        depthSlider.allowsTickMarkValuesOnly = true
        depthSlider.integerValue = model.depth == MemoryGraphModel.allDepth ? Self.allDepthStep : model.depth
        depthSlider.controlSize = .small
        depthSlider.target = self
        depthSlider.action = #selector(depthChanged(_:))
        depthSlider.setAccessibilityLabel("Memory graph depth")
        section.addArrangedSubview(depthLabel)
        section.addArrangedSubview(depthSlider)
        depthSlider.widthAnchor.constraint(equalTo: section.widthAnchor).isActive = true
        let labels = NSButton(checkboxWithTitle: "Reference labels", target: self, action: #selector(labelsToggled(_:)))
        labels.controlSize = .small
        labels.state = .on
        section.addArrangedSubview(labels)
        let legend = panel.addSection("Legend")
        for (text, color) in [("IN  referenced by", incomingColor), ("OUT  references", outgoingColor),
                              ("SEL  selected", StudioTheme.ink)] {
            let dot = NSView()
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 4
            dot.layer?.backgroundColor = color.themed
            dot.widthAnchor.constraint(equalToConstant: 8).isActive = true
            dot.heightAnchor.constraint(equalToConstant: 8).isActive = true
            let row = NSStackView(views: [dot, StudioTheme.label(text, size: 11.5, color: StudioTheme.textSecondary)])
            row.orientation = .horizontal
            row.spacing = 8
            legend.addArrangedSubview(row)
        }
        emptyLabel.font = StudioTheme.font(14, .medium)
        emptyLabel.textColor = StudioTheme.textTertiary
        statsLabel.font = StudioTheme.mono(10.5, .medium)
        statsLabel.textColor = StudioTheme.textTertiary
        let zoomColumn = NSStackView()
        zoomColumn.orientation = .vertical
        zoomColumn.spacing = 0
        zoomColumn.edgeInsets = NSEdgeInsets(top: 3, left: 3, bottom: 3, right: 3)
        StudioTheme.stylePanel(zoomColumn, radius: 9)
        for (symbol, label, action) in [("plus", "Zoom in", #selector(zoomInTapped)), ("minus", "Zoom out", #selector(zoomOutTapped)),
                                        ("arrow.up.left.and.arrow.down.right", "Fit graph", #selector(fitTapped))] {
            zoomColumn.addArrangedSubview(ForceGraphIconButton(symbol: symbol, label: label, target: self, action: action))
        }
        zoomColumn.isHidden = true  // the window's bottom bar has the zoom
        statsLabel.lineBreakMode = .byTruncatingTail
        statsLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for view in [panel, emptyLabel, statsLabel, zoomColumn] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            panel.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            panel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            panel.widthAnchor.constraint(equalToConstant: 196),
            emptyLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            zoomColumn.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            zoomColumn.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
            statsLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            statsLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
            statsLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -StudioBottomBar.clearance),
        ])
    }

    var depthLabelText: String { depthLabel.stringValue }

    /// The slider's last step, which stands for ``MemoryGraphModel/allDepth``.
    static let allDepthStep = 5

    static func depthTitle(_ depth: Int) -> String {
        depth == MemoryGraphModel.allDepth ? "Depth All" : "Depth \(depth)"
    }

    @objc private func depthChanged(_ sender: NSSlider) {
        model.depth = sender.integerValue >= Self.allDepthStep ? MemoryGraphModel.allDepth : sender.integerValue
        relayout(animated: animates && window != nil)
    }

    @objc private func labelsToggled(_ sender: NSButton) {
        showsLabels = sender.state == .on
        needsDisplay = true
    }

    @objc private func zoomInTapped() { setZoom(zoom * 1.2) }
    @objc private func zoomOutTapped() { setZoom(zoom / 1.2) }
    @objc private func fitTapped() { fitAll() }
}

extension NSImage {
    /// A copy of a template image filled with `color`.
    func tinted(_ color: NSColor) -> NSImage {
        let image = NSImage(size: size, flipped: false) { rect in
            self.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        image.isTemplate = false
        return image
    }
}
