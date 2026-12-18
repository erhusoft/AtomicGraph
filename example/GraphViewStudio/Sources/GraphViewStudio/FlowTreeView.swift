import AppKit

/// The Tree view: what runs from a trigger. The root is a function no call in the project reaches (an entry point or
/// an event handler) or the selection; under it come its conditions (`if`, `guard`, `switch`, loops, `do`/`catch`)
/// with their branches, and the calls in each branch, which open into the called function's own flow.
@MainActor
final class FlowTreeView: NSView {
    let model = FlowTreeModel()
    let treeView = FlowTreeDocumentView(frame: .zero)
    /// The same rows as a flowchart; the list keeps the selection and what is open.
    let diagramView = FlowDiagramView(frame: .zero)

    /// How the rows are drawn.
    enum DisplayMode: Int {
        case diagram, list
    }
    private(set) var displayMode: DisplayMode = .diagram
    /// The zoom changed: from the toolbar, ``fitAll()``, a pinch or ⌘-scroll, or the mode.
    var onZoomChanged: (() -> Void)?
    static let minimumZoom: CGFloat = 0.25
    static let maximumZoom: CGFloat = 2
    /// The diagram's zoom; the list is always at 100 %.
    var zoom: CGFloat { displayMode == .diagram ? diagramScroll.magnification : 1 }
    /// The view that takes the keyboard in the current mode.
    var focusView: NSView { displayMode == .diagram ? diagramView : treeView }
    /// A row that stands for a function was selected.
    var onNodeSelected: ((String) -> Void)? {
        get { treeView.onNodeSelected }
        set { treeView.onNodeSelected = newValue }
    }
    /// A row was selected, whatever it stands for: a condition or a branch as well as a function.
    var onRowSelected: ((FlowTreeRow) -> Void)? {
        get { treeView.onRowSelected }
        set { treeView.onRowSelected = newValue }
    }
    /// The root changed: from the Trigger menu, ``focus(_:)`` or ``selectTrigger(at:)``.
    var onRootChanged: (() -> Void)?
    /// Color for a module (shared with the force graph so every view agrees).
    var colorForModule: ((String) -> NSColor)? {
        get { treeView.colorForModule }
        set {
            treeView.colorForModule = newValue
            diagramView.colorForModule = newValue
        }
    }
    /// Width on the trailing side that an overlay covers, such as the docked detail card; the rows stay clear of it.
    var trailingInset: CGFloat = 0 {
        didSet {
            scrollTrailing?.constant = -max(0, trailingInset)
            diagramTrailing?.constant = -max(0, trailingInset)
            barTrailing?.constant = -max(0, trailingInset)
        }
    }

    private let triggerMenu = FlowMenuButton(frame: .zero, pullsDown: false)
    private let scroll = StudioScrollView()
    private let diagramScroll = StudioScrollView()
    private let modeControl = FlowSegmentedBar()
    private var diagramTrailing: NSLayoutConstraint?
    private let emptyLabel = NSTextField(labelWithString: "This map has no flow. Generate it again from the sources to see conditions and calls.")
    private var scrollTrailing: NSLayoutConstraint?
    private var barTrailing: NSLayoutConstraint?
    private var triggers: [String] = []


    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = StudioTheme.canvas.themed
        clipsToBounds = true
        treeView.model = model
        diagramView.list = treeView
        treeView.onDisplayChanged = { [weak self] rowsChanged in
            guard let self else { return }
            if rowsChanged { diagramView.reload() } else { diagramView.needsDisplay = true }
        }
        diagramView.onZoomRequest = { [weak self] zoom, point in self?.setZoom(zoom, centeredAt: point) }
        buildChrome()
        setDisplayMode(.diagram)
        NotificationCenter.default.addObserver(self, selector: #selector(liveZoomEnded),
                                               name: NSScrollView.didEndLiveMagnifyNotification, object: diagramScroll)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Reads a map's flows; the same map again keeps the root and what is open.
    func setMap(_ map: ProjectMap?) {
        guard map != model.map else { return }
        model.setMap(map)
        triggers = model.triggers
        triggerMenu.removeAllItems()
        let tint = FlowTreeDocumentView.style(for: .trigger).color
        for id in triggers {
            let module = model.module(of: id).map { "  ·  \($0)" } ?? ""
            triggerMenu.addChoice(model.qualifiedTitle(of: id) + module, value: id, symbol: "bolt.fill", tint: tint)
        }
        emptyLabel.isHidden = !triggers.isEmpty
        syncTriggerMenu()
        treeView.reload()
    }

    /// The trigger menu of the bar: for tests.
    var triggerMenuButton: FlowMenuButton? { triggerMenu }

    /// The trigger titles the menu offers, in order.
    var triggerTitles: [String] { triggers.map { model.title(of: $0) ?? $0 } }

    /// The title of the trigger the menu shows as chosen; `nil` when the root is no trigger.
    var selectedTriggerTitle: String? {
        let index = triggerMenu.indexOfSelectedItem
        return triggerTitles.indices.contains(index) ? triggerTitles[index] : nil
    }

    /// Roots the tree at `id`, a function; anything else leaves the tree as it is.
    func focus(_ id: String?) {
        guard let id, model.title(of: id) != nil, id != model.rootID else { return }
        model.rootID = id
        treeView.selectedRowID = "root"
        syncTriggerMenu()
        treeView.reload()
        if displayMode == .diagram { diagramView.revealRoot() }
        onRootChanged?()
    }

    /// A root when the tree has none: an entry point by name, else the first trigger.
    func rootAtEntryPoint() {
        guard model.rootID == nil else { return }
        focus(triggers.first)
    }

    func selectTrigger(at index: Int) {
        guard triggers.indices.contains(index) else { return }
        triggerMenu.selectItem(at: index)
        focus(triggers[index])
    }

    /// Shows the rows as a flowchart or as a list; both keep the same selection and open rows.
    func setDisplayMode(_ mode: DisplayMode) {
        let hadFocus = window?.firstResponder === focusView
        displayMode = mode
        modeControl.select(mode.rawValue, animated: modeControl.window != nil)
        diagramScroll.isHidden = mode != .diagram
        scroll.isHidden = mode != .list
        if mode == .diagram {
            diagramView.reload()
            diagramView.revealSelection()
        } else if let id = treeView.selectedRowID {
            treeView.reveal(id)
        }
        if hadFocus || window?.firstResponder === (mode == .diagram ? treeView : diagramView) {
            window?.makeFirstResponder(focusView)
        }
        onZoomChanged?()
    }

    /// Zooms the diagram, kept between ``minimumZoom`` and ``maximumZoom``, around `point` in the diagram or the
    /// middle of what shows. The list does not zoom.
    func setZoom(_ value: CGFloat, centeredAt point: NSPoint? = nil) {
        guard displayMode == .diagram else { return }
        let clamped = min(max(value, Self.minimumZoom), Self.maximumZoom)
        let clip = diagramScroll.contentView.bounds
        diagramScroll.setMagnification(clamped, centeredAt: point ?? NSPoint(x: clip.midX, y: clip.midY))
        diagramView.updateSize()
        onZoomChanged?()
    }

    /// Zooms out until the whole diagram shows, never past 100 %, and scrolls to its start.
    func fitAll() {
        guard displayMode == .diagram else { return }
        layoutSubtreeIfNeeded()
        let content = diagramView.contentSize
        let available = diagramScroll.contentSize
        guard content.width > 0, content.height > 0, available.width > 0, available.height > 0 else { return }
        let fit = min(available.width / content.width, available.height / content.height, 1)
        diagramScroll.magnification = min(max(fit, Self.minimumZoom), Self.maximumZoom)
        diagramView.updateSize()
        diagramView.scroll(clipTo: .zero)
        onZoomChanged?()
    }

    @objc private func liveZoomEnded() {
        diagramView.updateSize()
        onZoomChanged?()
    }

    private func syncTriggerMenu() {
        if let root = model.rootID, let index = triggers.firstIndex(of: root) {
            triggerMenu.selectItem(at: index)
        } else {
            triggerMenu.select(nil)
        }
    }

    // MARK: Chrome

    /// The tree's tools, for the bar at the bottom of the window: diagram or list, and opening or closing every row.
    func makeTools() -> [NSView] {
        for (mode, title, help) in [(DisplayMode.diagram, "Diagram", "A flowchart from left to right"),
                                    (.list, "List", "An outline, one row per line")] {
            let segment = modeControl.addSegment(title, identifier: "tree.mode.\(mode.rawValue)", target: self, action: #selector(modeChosen(_:)))
            segment.tag = mode.rawValue
            segment.toolTip = help
        }
        modeControl.select(displayMode.rawValue, animated: false)
        modeControl.widthAnchor.constraint(equalToConstant: 140).isActive = true
        modeControl.heightAnchor.constraint(equalToConstant: 30).isActive = true
        return [
            modeControl,
            StudioTitlebarButton.icon("rectangle.expand.vertical", "Expand all", target: self, action: #selector(expandAll)),
            StudioTitlebarButton.icon("rectangle.compress.vertical", "Collapse all", target: self, action: #selector(collapseAll)),
        ]
    }

    private func buildChrome() {
        // A list needs its width: the controls sit in a bar above it rather than in a floating panel.
        let bar = NSStackView()
        bar.orientation = .horizontal
        bar.alignment = .centerY
        bar.spacing = 8
        bar.edgeInsets = NSEdgeInsets(top: 0, left: 14, bottom: 0, right: 14)
        let bolt = NSImageView(image: NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold)) ?? NSImage())
        bolt.contentTintColor = FlowTreeDocumentView.style(for: .trigger).color
        triggerMenu.placeholder = "Choose a trigger…"
        triggerMenu.minimumListWidth = 440
        triggerMenu.accent = FlowTreeDocumentView.style(for: .trigger).color
        triggerMenu.target = self
        triggerMenu.action = #selector(triggerChosen(_:))
        triggerMenu.setAccessibilityLabel("Trigger")
        triggerMenu.widthAnchor.constraint(equalToConstant: 260).isActive = true
        bar.addArrangedSubview(bolt)
        bar.addArrangedSubview(StudioTheme.label("Trigger", size: 11.5, weight: .semibold, color: StudioTheme.textSecondary))
        bar.addArrangedSubview(triggerMenu)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        bar.addArrangedSubview(spacer)
        // The legend drops out first when the bar is narrow.
        for kind in [FlowTreeRow.Kind.trigger, .condition, .branch, .action, .recursion] {
            let style = FlowTreeDocumentView.style(for: kind)
            let icon = NSImageView(image: NSImage(systemSymbolName: style.symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 9.5, weight: .semibold)) ?? NSImage())
            icon.contentTintColor = style.color
            let item = NSStackView(views: [icon, StudioTheme.label(style.legend, size: 10.5, color: StudioTheme.textTertiary)])
            item.orientation = .horizontal
            item.spacing = 4
            item.toolTip = style.help
            bar.addArrangedSubview(item)
            bar.setVisibilityPriority(.detachOnlyIfNecessary, for: item)
            item.setContentCompressionResistancePriority(.init(2), for: .horizontal)
        }
        let divider = NSView()
        divider.wantsLayer = true
        divider.isHidden = true  // the bar sits on the canvas
        scroll.documentView = treeView
        scroll.hasHorizontalScroller = true
        emptyLabel.font = StudioTheme.font(14, .medium)
        emptyLabel.textColor = StudioTheme.textTertiary
        emptyLabel.isHidden = true
        diagramScroll.documentView = diagramView
        diagramScroll.hasHorizontalScroller = true
        diagramScroll.allowsMagnification = true
        diagramScroll.minMagnification = Self.minimumZoom
        diagramScroll.maxMagnification = Self.maximumZoom
        for view in [bar, divider, scroll, diagramScroll, emptyLabel] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        let trailing = scroll.trailingAnchor.constraint(equalTo: trailingAnchor)
        scrollTrailing = trailing
        let diagramTrailing = diagramScroll.trailingAnchor.constraint(equalTo: trailingAnchor)
        self.diagramTrailing = diagramTrailing
        let barTrailing = bar.trailingAnchor.constraint(equalTo: trailingAnchor)
        barTrailing.priority = .defaultHigh
        self.barTrailing = barTrailing
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: topAnchor),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor),
            barTrailing,
            bar.heightAnchor.constraint(equalToConstant: 40),
            divider.topAnchor.constraint(equalTo: bar.bottomAnchor),
            divider.leadingAnchor.constraint(equalTo: leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: trailingAnchor),
            divider.heightAnchor.constraint(equalToConstant: 1),
            scroll.topAnchor.constraint(equalTo: divider.bottomAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            trailing,
            diagramScroll.topAnchor.constraint(equalTo: divider.bottomAnchor),
            diagramScroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            diagramScroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            diagramTrailing,
            emptyLabel.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    override func layout() {
        super.layout()
        treeView.updateSize()
        diagramView.updateSize()
    }

    @objc private func modeChosen(_ sender: NSButton) {
        setDisplayMode(DisplayMode(rawValue: sender.tag) ?? .diagram)
    }

    @objc private func triggerChosen(_ sender: NSPopUpButton) { selectTrigger(at: sender.indexOfSelectedItem) }

    @objc private func expandAll() {
        model.expandAll()
        treeView.reload()
    }

    @objc private func collapseAll() {
        model.collapseAll()
        treeView.reload()
    }
}

/// The rows of the Tree view, drawn as an outline with indent guides: a chevron for rows that open, an icon and
/// color per kind, the module of each call and the source line of each condition and call.
@MainActor
final class FlowTreeDocumentView: NSView {
    static let rowHeight: CGFloat = 28
    private static let indent: CGFloat = 22
    private static let leading: CGFloat = 14
    private static let top: CGFloat = 12

    weak var model: FlowTreeModel?
    var onNodeSelected: ((String) -> Void)?
    var onRowSelected: ((FlowTreeRow) -> Void)?
    var colorForModule: ((String) -> NSColor)?
    /// The rows changed (`true`) or only the selection (`false`): the diagram draws the same state.
    var onDisplayChanged: ((Bool) -> Void)?
    var selectedRowID: String? {
        didSet {
            guard selectedRowID != oldValue else { return }
            needsDisplay = true
            onDisplayChanged?(false)
        }
    }
    private var rows: [FlowTreeRow] = []
    private var rowIndex: [String: Int] = [:]
    private var contentWidth: CGFloat = 0

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    struct Style {
        let symbol: String
        let color: NSColor
        let legend: String
        let help: String
    }

    static func style(for kind: FlowTreeRow.Kind) -> Style {
        switch kind {
        case .trigger: Style(symbol: "bolt.fill", color: StudioTheme.vivid(0xFBBF24), legend: "Trigger",
                             help: "Where the flow starts: an entry point or an event handler")
        case .condition: Style(symbol: "diamond.fill", color: StudioTheme.vivid(0xFB923C), legend: "Condition",
                               help: "if, guard, switch, a loop or do/catch")
        case .branch: Style(symbol: "arrow.turn.down.right", color: StudioTheme.vivid(0x9AA1AE), legend: "Branch",
                            help: "then and else, each case, a loop body, catch")
        case .action: Style(symbol: "arrow.right.circle.fill", color: StudioTheme.vivid(0x4ADE80), legend: "Action",
                            help: "A call: it opens into the called function's flow")
        case .candidate: Style(symbol: "questionmark.circle", color: StudioTheme.vivid(0x7C8CFF), legend: "Possible",
                               help: "One of the functions an ambiguous call may reach")
        case .recursion: Style(symbol: "arrow.triangle.2.circlepath", color: StudioTheme.vivid(0x646B78), legend: "Recursion",
                               help: "A call back into a function already open above")
        }
    }

    /// Re-reads the rows from the model.
    func reload() {
        rows = model?.rows ?? []
        rowIndex = Dictionary(uniqueKeysWithValues: rows.enumerated().map { ($1.id, $0) })
        if let selected = selectedRowID, rowIndex[selected] == nil { selectedRowID = nil }
        let attributes = titleAttributes(for: .action)
        contentWidth = rows.reduce(0) { width, row in
            max(width, xOffset(row.depth) + 60 + ((row.owner.map { $0 + "." } ?? "") + row.title as NSString).size(withAttributes: attributes).width + 160)
        }
        updateSize()
        needsDisplay = true
        onDisplayChanged?(true)
    }

    /// Scrolls a row into view without selecting it.
    func reveal(_ id: String) {
        guard let index = rowIndex[id] else { return }
        scrollToVisible(rowRect(at: index).insetBy(dx: 0, dy: -Self.rowHeight))
    }

    func updateSize() {
        let visible = enclosingScrollView?.contentSize ?? bounds.size
        let size = NSSize(width: max(visible.width, contentWidth),
                          height: max(visible.height, CGFloat(rows.count) * Self.rowHeight + Self.top * 2))
        if frame.size != size { setFrameSize(size) }
    }

    private func xOffset(_ depth: Int) -> CGFloat { Self.leading + CGFloat(depth) * Self.indent }

    func rowRect(at index: Int) -> NSRect {
        NSRect(x: 0, y: Self.top + CGFloat(index) * Self.rowHeight, width: bounds.width, height: Self.rowHeight)
    }

    /// The chevron of a row that opens, in this view's coordinates.
    func disclosureRect(for id: String) -> NSRect? {
        guard let index = rowIndex[id], rows[index].hasChildren else { return nil }
        let rect = rowRect(at: index)
        return NSRect(x: xOffset(rows[index].depth) - 2, y: rect.minY, width: 18, height: rect.height)
    }

    func rowID(at point: NSPoint) -> String? {
        let index = Int(floor((point.y - Self.top) / Self.rowHeight))
        return rows.indices.contains(index) ? rows[index].id : nil
    }

    func isDisclosure(at point: NSPoint) -> Bool {
        guard let id = rowID(at: point), let rect = disclosureRect(for: id) else { return false }
        return rect.insetBy(dx: -4, dy: 0).contains(point)
    }

    /// Selects a row and reports it; a row that stands for a function also reports that function.
    func selectRow(_ id: String) {
        guard let index = rowIndex[id] else { return }
        selectedRowID = id
        scrollToVisible(rowRect(at: index).insetBy(dx: 0, dy: -Self.rowHeight))
        onRowSelected?(rows[index])
        if let node = rows[index].nodeID { onNodeSelected?(node) }
    }

    func toggleRow(_ id: String) {
        model?.toggle(id)
        reload()
    }

    // MARK: Events

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        guard let id = rowID(at: point) else { return }
        if isDisclosure(at: point) || event.clickCount == 2 {
            toggleRow(id)
            if event.clickCount == 2 { return }
        }
        selectRow(id)
    }

    override func keyDown(with event: NSEvent) {
        let index = selectedRowID.flatMap { rowIndex[$0] }
        switch event.keyCode {
        case 125: // Down
            let next = index.map { min(rows.count - 1, $0 + 1) } ?? 0
            if rows.indices.contains(next) { selectRow(rows[next].id) }
        case 126: // Up
            let previous = index.map { max(0, $0 - 1) } ?? 0
            if rows.indices.contains(previous) { selectRow(rows[previous].id) }
        case 124: // Right opens
            if let index, rows[index].hasChildren, !rows[index].isExpanded { toggleRow(rows[index].id) }
        case 123: // Left closes, or moves to the parent
            guard let index else { return }
            if rows[index].isExpanded {
                toggleRow(rows[index].id)
            } else if let parent = rows[..<index].lastIndex(where: { $0.depth < rows[index].depth }) {
                selectRow(rows[parent].id)
            }
        case 49, 36: // Space and Return open or close
            if let index, rows[index].hasChildren { toggleRow(rows[index].id) }
        default:
            super.keyDown(with: event)
        }
    }

    // MARK: Drawing

    private func titleAttributes(for kind: FlowTreeRow.Kind) -> [NSAttributedString.Key: Any] {
        switch kind {
        case .trigger:
            [.font: NSFont.monospacedSystemFont(ofSize: 13, weight: .bold), .foregroundColor: StudioTheme.textPrimary]
        case .condition:
            [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold), .foregroundColor: StudioTheme.vivid(0xFDBA74)]
        case .branch:
            [.font: StudioTheme.font(11, .bold), .foregroundColor: StudioTheme.textSecondary]
        case .recursion:
            [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), .foregroundColor: StudioTheme.textTertiary]
        case .action, .candidate:
            [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .medium), .foregroundColor: StudioTheme.textPrimary]
        }
    }

    private static func branchColor(_ title: String) -> NSColor {
        switch title {
        case "then", "do", "each", "loop": StudioTheme.vivid(0x4ADE80)
        case "else": StudioTheme.vivid(0xF87171)
        default: title.hasPrefix("catch") ? StudioTheme.vivid(0xF87171) : StudioTheme.vivid(0x22D3EE)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        StudioTheme.canvas.setFill()
        dirtyRect.fill()
        guard !rows.isEmpty else { return }
        let first = max(0, Int(floor((dirtyRect.minY - Self.top) / Self.rowHeight)))
        let last = min(rows.count - 1, Int(ceil((dirtyRect.maxY - Self.top) / Self.rowHeight)))
        guard first <= last else { return }
        let lineAttributes: [NSAttributedString.Key: Any] = [.font: StudioTheme.mono(10, .medium), .foregroundColor: StudioTheme.textTertiary]
        let moduleFont = StudioTheme.font(10.5, .semibold)
        for index in first...last {
            let row = rows[index]
            let rect = rowRect(at: index)
            if row.id == selectedRowID {
                StudioTheme.accentSoft.setFill()
                NSBezierPath(roundedRect: rect.insetBy(dx: 6, dy: 2), xRadius: 6, yRadius: 6).fill()
            }
            // Indent guides, one per level above the row.
            StudioTheme.hairline.setFill()
            for level in 0..<row.depth {
                NSRect(x: xOffset(level) + 7, y: rect.minY, width: 1, height: rect.height).fill()
            }
            var x = xOffset(row.depth)
            if row.hasChildren, let chevron = NSImage(systemSymbolName: row.isExpanded ? "chevron.down" : "chevron.right",
                                                       accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 9, weight: .bold)) {
                let tinted = chevron.tinted(StudioTheme.textSecondary)
                tinted.draw(in: NSRect(x: x + 1, y: rect.midY - tinted.size.height / 2, width: tinted.size.width, height: tinted.size.height))
            }
            x += 16
            let style = Self.style(for: row.kind)
            if row.kind == .branch {
                // A branch is a small pill: green for the path taken when the condition holds, red for else and catch.
                let color = Self.branchColor(row.title)
                let text = row.title as NSString
                let attributes: [NSAttributedString.Key: Any] = [.font: StudioTheme.font(10.5, .bold), .foregroundColor: color]
                let size = text.size(withAttributes: attributes)
                let pill = NSRect(x: x, y: rect.midY - 9, width: min(size.width + 16, 360), height: 18)
                color.withAlphaComponent(0.14).setFill()
                NSBezierPath(roundedRect: pill, xRadius: 9, yRadius: 9).fill()
                text.draw(in: pill.insetBy(dx: 8, dy: (pill.height - size.height) / 2), withAttributes: attributes)
                continue
            }
            if let icon = NSImage(systemSymbolName: style.symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: row.kind == .trigger ? 12 : 10.5, weight: .semibold))?.tinted(style.color) {
                icon.draw(in: NSRect(x: x, y: rect.midY - icon.size.height / 2, width: icon.size.width, height: icon.size.height))
                x += max(16, icon.size.width) + 6
            }
            var attributes = titleAttributes(for: row.kind)
            if row.kind == .action, row.nodeID == nil {
                // A call outside the project (or one left unresolved) has nowhere to open into.
                attributes[.foregroundColor] = StudioTheme.textSecondary
            }
            if let owner = row.owner {
                // The type, dimmed, tells apart functions of the same name: `CrashReporter.start`, `Reachability.start`.
                var ownerAttributes = attributes
                ownerAttributes[.foregroundColor] = StudioTheme.textTertiary
                ownerAttributes[.font] = NSFont.monospacedSystemFont(ofSize: (attributes[.font] as? NSFont)?.pointSize ?? 12, weight: .regular)
                let text = (owner + ".") as NSString
                let size = text.size(withAttributes: ownerAttributes)
                text.draw(at: NSPoint(x: x, y: rect.midY - size.height / 2), withAttributes: ownerAttributes)
                x += size.width
            }
            let title = row.title as NSString
            let size = title.size(withAttributes: attributes)
            title.draw(at: NSPoint(x: x, y: rect.midY - size.height / 2), withAttributes: attributes)
            x += size.width + 10
            if row.kind == .recursion {
                let note = "↺ already open above" as NSString
                note.draw(at: NSPoint(x: x, y: rect.midY - 7), withAttributes: lineAttributes)
                x += note.size(withAttributes: lineAttributes).width + 10
            }
            if let module = row.module, row.kind != .condition {
                let color = colorForModule?(module) ?? StudioTheme.neutralNode
                let text = module as NSString
                let attributes: [NSAttributedString.Key: Any] = [.font: moduleFont, .foregroundColor: color]
                let size = text.size(withAttributes: attributes)
                let tag = NSRect(x: x, y: rect.midY - 8, width: size.width + 12, height: 16)
                color.withAlphaComponent(0.13).setFill()
                NSBezierPath(roundedRect: tag, xRadius: 8, yRadius: 8).fill()
                text.draw(at: NSPoint(x: tag.minX + 6, y: tag.midY - size.height / 2), withAttributes: attributes)
                x = tag.maxX + 10
            }
            if let line = row.line {
                ("L\(line)" as NSString).draw(at: NSPoint(x: x, y: rect.midY - 6.5), withAttributes: lineAttributes)
            }
        }
    }
}
