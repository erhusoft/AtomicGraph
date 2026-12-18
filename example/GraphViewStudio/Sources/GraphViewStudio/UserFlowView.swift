import AppKit

/// The Flow view: the app's screens as cards, each listing its UI events, with an arrow from every event to the
/// screen it leads to. It moves and zooms like the Tree diagram.
@MainActor
final class UserFlowView: NSView {
    let documentView = UserFlowDocumentView(frame: .zero)
    /// The flow shown: what the code has, with what the design plans.
    private(set) var flow = UserFlow()
    /// What the code has.
    private var foundFlow = UserFlow()
    /// What the user plans, kept per project.
    private(set) var design = FlowDesign()
    /// The design changed: the details describe it again.
    var onDesignChanged: (() -> Void)?
    /// The app-wide prefab catalog changed or was loaded for a project.
    var onPrefabsChanged: (([FlowPrefab]) -> Void)?
    private(set) var prefabs: [FlowPrefab] = []
    /// Dialog hooks keep names and destructive confirmation testable.
    var requestPrefabName: (String, String) -> String? = { title, initial in
        let alert = NSAlert()
        alert.messageText = title
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(string: initial)
        field.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return field.stringValue
    }
    var confirmPrefabDeletion: (String) -> Bool = { name in
        let alert = NSAlert()
        alert.messageText = "Delete prefab “\(name)”?"
        alert.informativeText = "Screens and triggers already inserted in a flow will stay."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }
    /// A screen or an event was selected: its node.
    var onNodeSelected: ((String) -> Void)? {
        get { documentView.onNodeSelected }
        set { documentView.onNodeSelected = newValue }
    }
    /// The selection changed, by a click, a design change or ``select(_:)``.
    var onSelectionChanged: ((String?) -> Void)? {
        get { documentView.onSelectionChanged }
        set { documentView.onSelectionChanged = newValue }
    }
    /// An event was double-clicked: open what it runs.
    var onEventOpened: ((String) -> Void)? {
        get { documentView.onEventOpened }
        set { documentView.onEventOpened = newValue }
    }
    var onZoomChanged: (() -> Void)?
    var colorForModule: ((String) -> NSColor)? {
        get { documentView.colorForModule }
        set { documentView.colorForModule = newValue }
    }
    /// Width on the trailing side that an overlay covers, such as the docked detail card.
    var trailingInset: CGFloat = 0 {
        didSet {
            scrollTrailing?.constant = -max(0, trailingInset)
            barTrailing?.constant = -max(0, trailingInset)
        }
    }
    var zoom: CGFloat { scroll.magnification }
    /// Where card positions are kept, per project; `nil` keeps them only while the map is open.
    var preferences: (() -> UserDefaults?)?

    private let scroll = StudioScrollView()
    private let summary = StudioTheme.label("", size: 11.5, color: StudioTheme.textSecondary)
    private let emptyLabel = NSTextField(wrappingLabelWithString: "No screens found. A screen is a SwiftUI view or a view controller with UI events, or one that an event leads to. Generate the map again from the sources to read them, or add a screen to design one.")
    private var scrollTrailing: NSLayoutConstraint?
    private var barTrailing: NSLayoutConstraint?
    private var variablesPopover: NSPopover?
    private(set) var simulatorWindow: FlowSimulatorWindow?
    private var map: ProjectMap?
    /// The Quick Add menu: a search over what the library offers for the selection, at the point of work.
    let quickAddMenu = FlowQuickAddView(frame: .zero)
    /// Where a screen template chosen in the Quick Add menu goes, in the document view's coordinates: where the menu
    /// was opened with nothing selected; `nil` puts it where it shows and covers no card.
    private(set) var quickAddPoint: NSPoint?
    /// The selection the open menu offers items for.
    private var quickAddSelection: String?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = StudioTheme.canvas.themed
        clipsToBounds = true
        documentView.onZoomRequest = { [weak self] zoom, point in self?.setZoom(zoom, centeredAt: point) }
        documentView.onCardsMoved = { [weak self] positions in self?.savePositions(positions) }
        documentView.onLinkRequested = { [weak self] event, screen in self?.addLink(from: event, to: screen) }
        documentView.onDeleteRequested = { [weak self] id in self?.remove(id) }
        documentView.onManageRequested = { [weak self] id, command in self?.manage(id, command) ?? false }
        documentView.onLibraryDrop = { [weak self] item, point in self?.drop(item, at: point) ?? false }
        documentView.registerForDraggedTypes([FlowLibrary.pasteboardTypeName])
        documentView.onQuickAddRequested = { [weak self] point in self?.showQuickAdd(at: point) }
        documentView.onPointerDown = { [weak self] in self?.closeQuickAdd() }
        documentView.contextMenuProvider = { [weak self] id in self?.contextMenu(for: id) }
        documentView.libraryItemProvider = { [weak self] id in
            self?.prefabs.first { $0.libraryItem.id == id }?.libraryItem ?? FlowLibrary.item(id: id)
        }
        buildChrome()
        quickAddMenu.provider = { [weak self] query in
            guard let self else { return [] }
            return self.quickAddSections(for: self.quickAddSelection, query: query)
        }
        quickAddMenu.onChoose = { [weak self] item in self?.quickAdd(item) }
        quickAddMenu.onClose = { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.documentView)
        }
        // It keeps its place under the bar when the flow is resized.
        quickAddMenu.autoresizingMask = [.maxXMargin, .minYMargin]
        selectionBar.onTool = { [weak self] tool, button in self?.useTool(tool, from: button) }
        selectionBar.autoresizingMask = [.maxXMargin, .minYMargin]
        addSubview(selectionBar)
        documentView.onSelectionMoved = { [weak self] in self?.placeSelectionBar() }
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(placeSelectionBar),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        addSubview(quickAddMenu)
        NotificationCenter.default.addObserver(self, selector: #selector(liveZoomEnded),
                                               name: NSScrollView.didEndLiveMagnifyNotification, object: scroll)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Reads a map's screens; the same map again keeps the view as it is.
    func setMap(_ map: ProjectMap?) {
        guard map != self.map else { return }
        closeQuickAdd()
        variablesPopover?.close()
        simulatorWindow?.close()
        simulatorWindow = nil
        self.map = map
        reloadPrefabs()
        foundFlow = map.map(UserFlow.build) ?? UserFlow()
        design = loadDesign()
        flow = foundFlow.applying(design)
        documentView.setFlow(flow, positions: loadPositions())
        updateSummary()
        documentView.scrollToStart()
    }

    private func updateSummary() {
        let planned = flow.screens.filter(\.isPlanned).count + flow.transitions.filter { $0.link != nil }.count
            + flow.screens.flatMap(\.events).filter(\.isPlanned).count
        summary.stringValue = flow.screens.isEmpty ? "" :
            "\(GraphStudioViewController.counted(flow.screens.count, "screen")) · \(GraphStudioViewController.counted(flow.transitions.count, "transition"))"
            + (planned == 0 ? "" : " · \(planned) planned")
            + (flow.startScreen.flatMap { flow.screen($0)?.name }.map { " · starts at \($0)" } ?? "")
        emptyLabel.isHidden = !flow.screens.isEmpty
    }

    /// What the bar says about the flow: its screens, transitions, what is planned and the start screen.
    var summaryText: String { summary.stringValue }

    // MARK: Design

    /// Adds a planned screen and selects it.
    @objc func addScreen() {
        guard map != nil else { return }
        var design = self.design
        let id = design.addScreen(named: "New Screen", avoiding: Set(flow.screens.map(\.name)))
        apply(design, selecting: id)
    }

    /// Adds a planned screen from a library template, with its events, in one design change, and selects it. Its
    /// top-left corner goes at `origin`, in the flow's coordinates, or, without one, where it shows and covers no card.
    @discardableResult
    func addScreen(from template: FlowScreenTemplate, at origin: CGPoint? = nil) -> String? {
        guard map != nil else { return nil }
        var design = self.design
        // Not the name of a real screen either.
        let id = design.addScreen(template, avoiding: Set(flow.screens.map(\.name)))
        let size = CGSize(width: UserFlowLayout.cardWidth, height: UserFlowLayout.cardHeight(eventCount: template.events.count))
        apply(design, selecting: id, placing: [id: origin ?? documentView.freeOrigin(for: size)])
        return id
    }

    /// Adds a planned event to a screen, planned or real, and selects it.
    @discardableResult
    func addEvent(to screen: String) -> String? {
        addEvent(to: screen, kind: "Button")
    }

    /// Adds a planned event of `kind` to a screen, planned or real, titled as ``FlowDesign/defaultTitle(for:)`` says,
    /// and selects it.
    @discardableResult
    func addEvent(to screen: String, kind: String) -> String? {
        guard flow.screen(screen) != nil else { return nil }
        var design = self.design
        let id = design.addEvent(to: screen, title: FlowDesign.defaultTitle(for: kind), kind: kind)
        apply(design, selecting: id)
        return id
    }

    /// A chip of the library dropped at `point`, in the document view's coordinates: a template puts its screen's
    /// top-left corner there; a trigger goes on the screen under it, or turns the planned event under it into its
    /// kind; an action joins the event under it, or a new button on the screen under it. Whether anything was dropped:
    /// nothing is on empty canvas.
    @discardableResult
    func drop(_ item: FlowLibraryItem, at point: NSPoint) -> Bool {
        documentView.clearLibraryHover()
        guard map != nil, let target = documentView.libraryDropTarget(for: item, at: point) else { return false }
        if let prefab = item.prefab {
            switch target {
            case .canvas(let point): return insertPrefab(prefab, at: documentView.flowOrigin(of: point)) != nil
            case .screen(let screen): return insertPrefab(prefab, on: screen) != nil
            default: return false
            }
        }
        switch (item.content, target) {
        case (.screen(let template), .canvas(let point)):
            return addScreen(from: template, at: documentView.flowOrigin(of: point)) != nil
        case (.event(let kind), .screen(let screen)):
            return addEvent(to: screen, kind: kind) != nil
        case (.event(let kind), .event(let event)):
            changeKind(of: event, to: kind)
            return true
        case (.action, _), (.logic, _):
            guard let content = item.stepContent else { return false }
            switch target {
            case .screen(let screen): return addTrigger(on: screen, with: content) != nil
            case .event(let event): return addStep(content, into: FlowDesign.Container(event: event)) != nil
            case .step(let id): return design.container(into: id).flatMap { addStep(content, into: $0) } != nil
            case .canvas: return false
            }
        default:
            return false
        }
    }

    /// Adds a step at the end of a list (an event's own steps or a branch) and selects it.
    @discardableResult
    func addStep(_ content: FlowDesign.Node.Content, into container: FlowDesign.Container, selectsIt: Bool = true) -> String? {
        guard flow.event(container.event) != nil else { return nil }
        var design = self.design
        let id = design.add(content, into: container)
        apply(design, selecting: selectsIt ? id : documentView.selectedID)
        return id
    }

    /// Adds a step right after another, in its list, and selects it.
    @discardableResult
    func addStep(_ content: FlowDesign.Node.Content, after id: String) -> String? {
        var design = self.design
        guard flow.step(id) != nil, let added = design.insert(content, after: id) else { return nil }
        apply(design, selecting: added)
        return added
    }

    /// Adds a new condition or delay to a list and selects it, so what is added next goes inside it.
    @discardableResult
    func addLogic(_ logic: FlowLogic, into container: FlowDesign.Container) -> String? {
        addStep(logic.defaultContent, into: container)
    }

    /// Changes a condition's expression or a delay's seconds; the selection stays.
    func setContent(_ id: String, _ content: FlowDesign.Node.Content) {
        var design = self.design
        design.setContent(id, content)
        apply(design, selecting: documentView.selectedID)
    }

    /// Shows another design in place of this one, kept for the project; the selection stays where it can.
    func replaceDesign(_ design: FlowDesign) {
        apply(design, selecting: documentView.selectedID)
    }

    /// Adds a new action of `kind` at the end of an event's steps, planned or real, and selects it.
    @discardableResult
    func addAction(_ kind: FlowAction.Kind, to event: String) -> String? {
        addAction(kind.defaultAction, to: event)
    }

    @discardableResult
    func addAction(_ action: FlowAction, to event: String) -> String? {
        addStep(.action(action), into: FlowDesign.Container(event: event))
    }

    /// Adds a planned `Button "New"` to a screen holding a new action of `kind`, in one design change, and selects the
    /// action.
    @discardableResult
    func addTrigger(on screen: String, with kind: FlowAction.Kind) -> String? {
        addTrigger(on: screen, with: .action(kind.defaultAction))
    }

    /// Adds a planned `Button "New"` to a screen holding `content` as its first step, and selects the step.
    @discardableResult
    func addTrigger(on screen: String, with content: FlowDesign.Node.Content) -> String? {
        guard flow.screen(screen) != nil else { return nil }
        var design = self.design
        let event = design.addEvent(to: screen, title: FlowDesign.defaultTitle(for: "Button"), kind: "Button")
        let id = design.add(content, into: FlowDesign.Container(event: event))
        apply(design, selecting: id)
        return id
    }

    /// Changes a planned action's parameters; the selection stays.
    func setAction(_ id: String, _ action: FlowAction) {
        var design = self.design
        design.setAction(id, action)
        apply(design, selecting: documentView.selectedID)
    }

    func setCall(_ id: String, _ settings: FlowCallSettings) {
        var design = self.design
        design.setCall(id, settings)
        apply(design, selecting: documentView.selectedID)
    }

    func setTrigger(_ id: String, _ settings: FlowTriggerSettings) {
        var design = self.design
        design.setTrigger(id, settings)
        apply(design, selecting: documentView.selectedID)
    }

    func setDelayExpression(_ id: String, _ expression: String) {
        var design = self.design
        design.setDelayExpression(id, expression)
        apply(design, selecting: documentView.selectedID)
    }

    @objc func openSimulator() {
        guard map != nil else { return }
        if simulatorWindow?.window?.isVisible == true {
            simulatorWindow?.window?.makeKeyAndOrderFront(nil)
            return
        }
        simulatorWindow = FlowSimulatorWindow { [weak self] in
            guard let self, self.map != nil else { return nil }
            return (self.design, self.flow)
        }
        simulatorWindow?.showWindow(nil)
    }

    @objc private func editVariables(_ sender: NSButton) {
        guard map != nil, sender.window != nil else { return }
        let variables = design.variables ?? []
        let editor = FlowTextEditor(
            title: "Project Variables",
            help: "Enter one name = expression per line. Initial values can refer to variables listed above them.",
            initial: variables.map { "\($0.name) = \($0.expression)" }.joined(separator: "\n"),
            preview: { source in
                let values = try FlowVariable.initialValues(FlowVariable.parse(source))
                return values.isEmpty ? "No variables defined." :
                    values.keys.sorted().map { "\($0) = \(values[$0]?.description ?? "")" }.joined(separator: " · ")
            },
            apply: { [weak self] source in
                guard let self else { return }
                let variables = try FlowVariable.parse(source)
                var next = self.design
                next.variables = variables.isEmpty ? nil : variables
                self.replaceDesign(next)
            })
        let popover = NSPopover()
                popover.behavior = .transient
        popover.contentViewController = editor
        editor.onClose = { [weak popover] in popover?.close() }
        variablesPopover?.close()
        variablesPopover = popover
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
    }

    /// Moves a planned step among its event's steps; the selection stays.
    func moveStep(_ id: String, by offset: Int) {
        var design = self.design
        design.move(id, by: offset)
        apply(design, selecting: documentView.selectedID)
    }

    /// Gives a planned event another kind; a title that only named its kind (`sheet`, `Button "New"`) names the new
    /// one, while a title the user wrote stays.
    func changeKind(of id: String, to kind: String) {
        guard let event = design.events.first(where: { $0.id == id }) else { return }
        var design = self.design
        design.setKind(id, kind)
        if event.title == FlowDesign.defaultTitle(for: event.kind) { design.rename(id, to: FlowDesign.defaultTitle(for: kind)) }
        apply(design, selecting: id)
    }

    /// The screen a new event goes on: the selected screen, or the screen of the selected event or step.
    var targetScreen: String? {
        guard let id = documentView.selectedID else { return nil }
        if flow.screen(id) != nil { return id }
        let event = targetEvent ?? id
        return flow.screens.first { $0.events.contains { $0.id == event } }?.id
    }

    /// The event a new action goes on: the selected event, or the event of the selected step.
    var targetEvent: String? {
        guard let id = documentView.selectedID else { return nil }
        if flow.event(id) != nil { return id }
        return flow.step(id)?.event
    }

    /// The list a new step goes in: the selected event's own steps, the branch of a selected condition, Else row or
    /// delay, or the list of a selected action.
    var targetContainer: FlowDesign.Container? {
        guard let id = documentView.selectedID else { return nil }
        if flow.event(id) != nil { return FlowDesign.Container(event: id) }
        if let step = flow.step(id), !step.isPlanned { return FlowDesign.Container(event: step.event) }
        return design.container(into: id)
    }

    // MARK: Selection bar

    /// The tools over the selection.
    let selectionBar = FlowSelectionBar()

    /// Puts the bar over the selection's card, or under it when there is no room, and hides it when neither shows.
    @objc private func placeSelectionBar() {
        guard let id = documentView.selectedID, let card = documentView.cardOfSelection else {
            selectionBar.isHidden = true
            return
        }
        selectionBar.show(selectionTools(id), isStart: flow.startScreen == id, isDisabled: design.presentation(of: id)?.disabled == true)
        let size = selectionBar.frame.size
        let frame = convert(card, from: documentView)
        var area = scroll.frame.insetBy(dx: 8, dy: 4)
        // This view is not flipped: the tools at the bottom of the window cover its lowest part.
        area.size.height -= StudioBottomBar.clearance
        area.origin.y += StudioBottomBar.clearance
        let gap: CGFloat = 16
        let above = frame.maxY + gap, below = frame.minY - gap - size.height
        let y: CGFloat
        if above >= area.minY, above + size.height <= area.maxY {
            y = above
        } else if below >= area.minY, below + size.height <= area.maxY {
            y = below
        } else {
            selectionBar.isHidden = true
            return
        }
        guard frame.maxX > area.minX, frame.minX < area.maxX, size.width <= area.width else {
            selectionBar.isHidden = true
            return
        }
        let x = min(max(frame.midX - size.width / 2, area.minX), area.maxX - size.width)
        selectionBar.setFrameOrigin(NSPoint(x: x.rounded(), y: y.rounded()))
        selectionBar.isHidden = false
    }

    /// What the bar offers for a screen, an event or a step.
    private func selectionTools(_ id: String) -> [FlowSelectionBar.Tool] {
        var tools: [FlowSelectionBar.Tool] = [.add]
        if flow.screen(id) != nil { tools += [.start, .run] }
        let planned = design.node(id) != nil || flow.event(id)?.isPlanned == true
        if planned { tools += [.duplicate, .disable] }
        if FlowDesign.isPlanned(id), FlowDesign.owner(ofBranch: id)?.id == nil { tools.append(.delete) }
        if contextMenu(for: id) != nil { tools.append(.more) }
        return tools
    }

    private func useTool(_ tool: FlowSelectionBar.Tool, from button: NSButton) {
        guard let id = documentView.selectedID else { return }
        switch tool {
        case .add: showQuickAdd()
        case .start: setStartScreen(flow.startScreen == id ? nil : id)
        case .run: openSimulator()
        case .duplicate: manage(id, .duplicate)
        case .disable: manage(id, .disable)
        case .delete: remove(id)
        case .more: contextMenu(for: id)?.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 6), in: button)
        }
    }

    // MARK: Quick Add

    /// Whether the Quick Add menu shows.
    var isQuickAddShown: Bool { !quickAddMenu.isHidden }

    /// The library's groups with what the Quick Add menu offers for `selection`, filtered by the library's search:
    /// screen templates with nothing selected; triggers, actions and logic for a screen; actions and logic for an event
    /// or a step (a condition, an Else row, a delay or an action); nothing for an id the flow does not show.
    func quickAddSections(for selection: String?, query: String) -> [FlowLibrarySection] {
        let offered: (FlowLibraryItem) -> Bool
        if let selection {
            if flow.screen(selection) != nil {
                offered = { $0.screenTemplate == nil }
            } else if flow.event(selection) != nil || flow.step(selection) != nil {
                offered = { $0.stepContent != nil }
            } else {
                return []
            }
        } else {
            offered = { $0.screenTemplate != nil }
        }
        return FlowLibrary.sections(tab: .all, query: query, collapsed: [], prefabs: prefabs).compactMap { section in
            let items = section.items.filter(offered)
            guard !items.isEmpty else { return nil }
            return FlowLibrarySection(group: section.group, count: items.count, isCollapsed: false, items: items)
        }
    }

    /// What the Quick Add menu offers for `selection`, in order; see ``quickAddSections(for:query:)``.
    func quickAddItems(for selection: String?, query: String) -> [FlowLibraryItem] {
        quickAddSections(for: selection, query: query).flatMap(\.items)
    }

    /// Where a Quick Add item goes, for the search field's placeholder.
    private func quickAddPlaceholder(for selection: String?) -> String {
        guard let selection else { return "Add a screen…" }
        if let screen = flow.screen(selection) { return "Add to \(screen.name)…" }
        if let event = flow.event(selection) { return "Add to \(event.title)…" }
        if let step = flow.step(selection) {
            if !step.isPlanned, let event = flow.event(step.event) { return "Add to \(event.title)…" }
            return step.action == nil ? "Add to \(step.title)…" : "Add after \(step.title)…"
        }
        return "Add…"
    }

    /// Opens the Quick Add menu for the selection, next to its "+" button. With nothing selected it offers screen
    /// templates and opens at `point` of the document view, where the template then goes, or, without one, in the
    /// middle of what shows.
    func showQuickAdd(at point: NSPoint? = nil) {
        guard map != nil else { return }
        // Placed from what shows now: the details may have just opened.
        layoutSubtreeIfNeeded()
        let selection = documentView.selectedID
        quickAddSelection = selection
        quickAddPoint = selection == nil ? point : nil
        let anchor: NSRect
        if selection != nil, let button = documentView.quickAddButtonFrame {
            anchor = button
        } else if let point {
            anchor = NSRect(origin: point, size: .zero)
        } else {
            let visible = documentView.visibleRect
            anchor = NSRect(x: visible.midX - FlowQuickAddView.width / 2, y: visible.midY - 120, width: 0, height: 0)
        }
        quickAddMenu.placeholder = quickAddPlaceholder(for: selection)
        quickAddMenu.present()
        placeQuickAdd(next: convert(anchor, from: documentView))
    }

    /// Puts the menu right of `anchor` with their tops level, or left of it when there is no room, kept inside what
    /// the flow shows.
    private func placeQuickAdd(next anchor: NSRect) {
        let size = quickAddMenu.frame.size
        let area = scroll.frame.insetBy(dx: 8, dy: 8)
        // Clear of the ports on the card's right edge.
        let gap: CGFloat = 16
        var x = anchor.maxX + gap
        if x + size.width > area.maxX { x = anchor.minX - gap - size.width }
        x = min(max(x, area.minX), max(area.minX, area.maxX - size.width))
        // This view is not flipped: the menu's top is its maxY.
        var top = anchor.maxY
        top = min(max(top, area.minY + size.height), area.maxY)
        quickAddMenu.setFrameOrigin(NSPoint(x: x, y: top - size.height))
    }

    func closeQuickAdd() {
        quickAddMenu.close()
    }

    /// Adds an item of the Quick Add menu as the library does, for the selection: a template where the menu was
    /// opened; a trigger on the selected screen; an action or logic on a new `Button "New"` of the selected screen, at
    /// the end of the selected event's steps, inside the selected condition, Else row or delay, or right after the
    /// selected action. What was added is selected, so the menu opens for it next. `nil` when the item is not offered
    /// for the selection.
    @discardableResult
    func quickAdd(_ item: FlowLibraryItem) -> String? {
        let selection = documentView.selectedID
        let point = quickAddPoint
        guard map != nil, quickAddItems(for: selection, query: "").contains(item) else { return nil }
        closeQuickAdd()
        quickAddPoint = nil
        if let prefab = item.prefab {
            let added = insertPrefab(prefab, on: selection, at: point.map(documentView.flowOrigin(of:)))
            window?.makeFirstResponder(documentView)
            return added
        }
        var added: String?
        switch item.content {
        case .screen(let template):
            added = addScreen(from: template, at: point.map(documentView.flowOrigin(of:)))
        case .event(let kind):
            added = selection.flatMap { addEvent(to: $0, kind: kind) }
        case .action, .logic:
            guard let content = item.stepContent, let selection else { break }
            if flow.screen(selection) != nil {
                added = addTrigger(on: selection, with: content)
            } else if design.node(selection)?.action != nil {
                added = addStep(content, after: selection)
            } else if let container = targetContainer {
                added = addStep(content, into: container)
            }
        }
        // The keyboard stays on the flow: A opens the menu again, Delete removes what was added.
        window?.makeFirstResponder(documentView)
        return added
    }

    override func viewDidHide() {
        super.viewDidHide()
        closeQuickAdd()
    }

    /// A link dragged from a port to a screen: an action's port points it there; an event's port appends an Open
    /// Page push to its steps. The action is selected.
    func addLink(from source: String, to screen: String) {
        var design = self.design
        if design.action(source) != nil {
            design.setTarget(of: source, to: screen)
            apply(design, selecting: source)
        } else if flow.event(source) != nil, let id = design.addLink(from: source, to: screen) {
            apply(design, selecting: id)
        }
    }

    func rename(_ id: String, to name: String) {
        var design = self.design
        design.rename(id, to: name)
        apply(design, selecting: id)
    }

    func setKind(_ id: String, _ kind: String) {
        var design = self.design
        design.setKind(id, kind)
        apply(design, selecting: id)
    }

    /// Chooses the screen the app starts at, planned or real, or clears the choice with `nil`; the selection stays.
    func setStartScreen(_ id: String?) {
        guard id.map({ flow.screen($0) != nil }) ?? true else { return }
        var design = self.design
        design.setStartScreen(id)
        apply(design, selecting: documentView.selectedID)
    }

    enum InteractionCommand: Int {
        case duplicate, disable, collapse, rename, comment
    }

    @discardableResult
    private func manage(_ id: String, _ command: InteractionCommand) -> Bool {
        var design = self.design
        let event = design.events.first { $0.id == id }
        let node = design.node(id)
        let branchOwner = FlowDesign.owner(ofBranch: id).flatMap { design.node($0.id) }
        if command == .collapse {
            guard event != nil || node != nil || branchOwner?.content.hasSecondaryBranch == true else {
                return false
            }
        } else {
            guard node != nil || event != nil else { return false }
        }
        var selected = id
        switch command {
        case .duplicate:
            guard let duplicate = design.duplicate(id) else { return false }
            selected = duplicate
        case .disable: design.toggleDisabled(id)
        case .collapse: design.toggleCollapsed(id)
        case .rename:
            let initial = node?.presentation?.name ?? event?.title ?? flow.step(id)?.title ?? ""
            guard let name = requestPrefabName("Rename interaction", initial) else { return true }
            design.rename(id, to: name)
        case .comment:
            let title = design.presentation(of: id)?.comment == nil ? "Add comment" : "Edit comment"
            guard let text = requestPrefabName(title, design.presentation(of: id)?.comment ?? "") else { return true }
            design.setComment(id, text)
        }
        apply(design, selecting: selected)
        return true
    }

    @objc private func menuManageInteraction(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let command = InteractionCommand(rawValue: sender.tag) else { return }
        manage(id, command)
    }

    // MARK: Context menu

    /// The menu of a card: set or clear it as the start screen, add a trigger with Quick Add and, for a planned screen,
    /// Delete; `nil` for anything else.
    func contextMenu(for id: String) -> NSMenu? {
        let screen = flow.screen(id)
        let event = flow.event(id)
        let step = flow.step(id)
        guard screen != nil || event != nil || step?.isPlanned == true else { return nil }
        let menu = NSMenu(title: screen?.name ?? event?.title ?? step?.title ?? "")
        menu.autoenablesItems = false
        func add(_ title: String, _ symbol: String, _ action: Selector) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = id
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            menu.addItem(item)
        }
        if screen != nil {
            if flow.startScreen == id {
                add("Clear start screen", "flag.slash", #selector(menuClearStart(_:)))
            } else {
                add("Set as start screen", "flag", #selector(menuSetStart(_:)))
            }
            add("Add trigger…", "plus", #selector(menuAddTrigger(_:)))
        }
        if let event, !event.sourceSteps.isEmpty {
            let shows = documentView.showsSourceSteps(of: id)
            add(shows ? "Hide code steps" : "Show code steps", shows ? "chevron.down" : "chevron.right", #selector(menuToggleSourceSteps(_:)))
        }
        if step == nil { add("Save as prefab…", "shippingbox", #selector(menuSavePrefab(_:))) }
        let node = design.node(id)
        let branch = FlowDesign.owner(ofBranch: id)?.id != nil
        let planned = event?.isPlanned == true || node != nil
        let presentation = design.presentation(of: id)
        func manageItem(_ title: String, _ symbol: String, _ command: InteractionCommand, key: String = "") {
            add(title, symbol, #selector(menuManageInteraction(_:)))
            menu.items.last?.tag = command.rawValue
            menu.items.last?.keyEquivalent = key
        }
        if planned {
            menu.addItem(.separator())
            manageItem("Duplicate", "plus.square.on.square", .duplicate, key: "d")
            manageItem("Rename…", "pencil", .rename, key: "r")
            manageItem(presentation?.disabled == true ? "Enable" : "Disable", "power", .disable)
            manageItem(presentation?.comment == nil ? "Add comment…" : "Edit comment…", "text.bubble", .comment)
        }
        if event?.isPlanned == true || node != nil || branch {
            let collapsed = branch ? presentation?.secondaryCollapsed : presentation?.collapsed
            let target = node?.action != nil ? "details" : "branch"
            manageItem(collapsed == true ? "Expand " + target : "Collapse " + target,
                       collapsed == true ? "chevron.right" : "chevron.down", .collapse)
        }
        if FlowDesign.isPlanned(id), !branch {
            menu.addItem(.separator())
            add("Delete", "trash", #selector(menuDelete(_:)))
        }
        return menu
    }

    @objc private func menuSavePrefab(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        promptToSavePrefab(from: id)
    }

    @objc private func menuToggleSourceSteps(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        documentView.toggleSourceSteps(of: id)
    }

    // MARK: Prefabs

    private func storedPrefabs() -> [FlowPrefab] {
        guard let defaults = preferences?() else { return prefabs }
        return defaults.data(forKey: "UserFlow.prefabs").flatMap {
            try? JSONDecoder().decode([FlowPrefab].self, from: $0)
        } ?? []
    }

    private func reloadPrefabs() {
        prefabs = storedPrefabs()
        onPrefabsChanged?(prefabs)
    }

    private func savePrefabs() {
        if let data = try? JSONEncoder().encode(prefabs) { preferences?()?.set(data, forKey: "UserFlow.prefabs") }
        onPrefabsChanged?(prefabs)
        if isQuickAddShown { quickAddMenu.setQuery(quickAddMenu.query) }
    }

    @discardableResult
    func savePrefab(from id: String, named name: String) -> FlowPrefab? {
        guard let prefab = FlowPrefab.capture(id, named: name, flow: flow, design: design) else { return nil }
        // Other windows may have saved since this flow loaded its catalog.
        prefabs = storedPrefabs()
        prefabs.append(prefab)
        savePrefabs()
        return prefab
    }

    func promptToSavePrefab(from id: String) {
        guard let initial = flow.screen(id)?.name ?? flow.event(id)?.title,
              let name = requestPrefabName("Save as prefab", initial) else { return }
        savePrefab(from: id, named: name)
    }

    @discardableResult
    func renamePrefab(_ id: String, to name: String) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        prefabs = storedPrefabs()
        guard !name.isEmpty, let index = prefabs.firstIndex(where: { $0.id == id }) else { return false }
        prefabs[index].name = name
        savePrefabs()
        return true
    }

    func promptToRenamePrefab(_ id: String) {
        guard let prefab = prefabs.first(where: { $0.id == id }),
              let name = requestPrefabName("Rename prefab", prefab.name) else { return }
        renamePrefab(id, to: name)
    }

    /// Deletes the reusable snapshot only after confirmation; existing copies remain independent.
    func promptToDeletePrefab(_ id: String) {
        guard let prefab = prefabs.first(where: { $0.id == id }), confirmPrefabDeletion(prefab.name) else { return }
        prefabs = storedPrefabs()
        prefabs.removeAll { $0.id == id }
        savePrefabs()
    }

    @discardableResult
    func insertPrefab(_ prefab: FlowPrefab, on screen: String? = nil, at origin: CGPoint? = nil) -> String? {
        guard map != nil else { return nil }
        var design = self.design
        guard let id = design.insertPrefab(prefab, on: screen, screens: flow.screens, functions: flow.functions) else { return nil }
        var placing: [String: CGPoint] = [:]
        if prefab.screenName != nil, let added = foundFlow.applying(design).screen(id) {
            let size = CGSize(width: UserFlowLayout.cardWidth, height: UserFlowLayout.cardHeight(added))
            placing[id] = origin ?? documentView.freeOrigin(for: size)
        }
        apply(design, selecting: id, placing: placing)
        return id
    }

    @objc private func menuSetStart(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        setStartScreen(id)
    }

    @objc private func menuClearStart(_ sender: NSMenuItem) {
        setStartScreen(nil)
    }

    /// Selects the card and opens Quick Add on it, which offers triggers first.
    @objc private func menuAddTrigger(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, flow.screen(id) != nil else { return }
        select(id)
        onNodeSelected?(id)
        showQuickAdd()
    }

    @objc private func menuDelete(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, FlowDesign.isPlanned(id) else { return }
        remove(id)
    }

    /// Removes a planned screen, event or step, and what depends on it.
    func remove(_ id: String) {
        var design = self.design
        design.remove(id)
        // The selection stays when it is still there.
        apply(design, selecting: documentView.selectedID)
    }

    /// Shows `design` with the code's flow, keeps it and selects `id`; `placing` puts cards' top-left corners, in the
    /// flow's coordinates, and keeps those positions too.
    private func apply(_ design: FlowDesign, selecting id: String?, placing: [String: CGPoint] = [:]) {
        guard design != self.design || id != documentView.selectedID else { return }
        self.design = design
        saveDesign()
        flow = foundFlow.applying(design)
        documentView.setFlow(flow, positions: documentView.positions.merging(placing) { _, new in new })
        placeSelectionBar()
        if !placing.isEmpty { savePositions(documentView.positions) }
        updateSummary()
        if let id, flow.screen(id) != nil || flow.event(id) != nil || flow.step(id) != nil {
            let selected = flow.step(id).flatMap { $0.isHidden ? $0.event : nil } ?? id
            select(selected)
            onNodeSelected?(selected)
        } else {
            select(nil)
        }
        onDesignChanged?()
    }

    private var designKey: String? { map.map { "UserFlow.design." + $0.project } }

    private func loadDesign() -> FlowDesign {
        guard let key = designKey, let data = preferences?()?.data(forKey: key),
              let design = try? JSONDecoder().decode(FlowDesign.self, from: data) else { return FlowDesign() }
        return design
    }

    private func saveDesign() {
        guard let key = designKey, let defaults = preferences?() else { return }
        if design == FlowDesign() {
            defaults.removeObject(forKey: key)
        } else if let data = try? JSONEncoder().encode(design) {
            defaults.set(data, forKey: key)
        }
    }

    /// Forgets the cards moved by hand: the columns as the flow lays them out.
    @objc func resetLayout() {
        documentView.setPositions([:])
        savePositions([:])
    }

    private var positionsKey: String? { map.map { "UserFlow.cardPositions." + $0.project } }

    private func loadPositions() -> [String: CGPoint] {
        guard let key = positionsKey, let stored = preferences?()?.dictionary(forKey: key) as? [String: [Double]] else { return [:] }
        return stored.compactMapValues { $0.count == 2 ? CGPoint(x: $0[0], y: $0[1]) : nil }
    }

    private func savePositions(_ positions: [String: CGPoint]) {
        guard let key = positionsKey, let defaults = preferences?() else { return }
        if positions.isEmpty {
            defaults.removeObject(forKey: key)
        } else {
            defaults.set(positions.mapValues { [Double($0.x), Double($0.y)] }, forKey: key)
        }
    }

    /// Selects a screen, event or step, if the flow shows it.
    func select(_ id: String?) {
        guard let id, let frame = documentView.cardFrame(of: id) ?? documentView.eventFrame(of: id) ?? documentView.stepFrame(of: id) else {
            documentView.selectedID = nil
            return
        }
        documentView.selectedID = id
        documentView.scrollToVisible(frame.insetBy(dx: -40, dy: -40))
    }

    func setZoom(_ value: CGFloat, centeredAt point: NSPoint? = nil) {
        let clamped = min(max(value, FlowTreeView.minimumZoom), FlowTreeView.maximumZoom)
        let clip = scroll.contentView.bounds
        scroll.setMagnification(clamped, centeredAt: point ?? NSPoint(x: clip.midX, y: clip.midY))
        documentView.updateSize()
        onZoomChanged?()
    }

    /// Zooms out until every screen shows, never past 100 %, and centers them.
    func fitAll() {
        layoutSubtreeIfNeeded()
        let content = documentView.contentFrame.insetBy(dx: -UserFlowLayout.margin / 2, dy: -UserFlowLayout.margin / 2)
        let available = scroll.contentSize
        guard content.width > 0, content.height > 0, available.width > 0, available.height > 0 else { return }
        scroll.magnification = min(max(min(available.width / content.width, available.height / content.height, 1),
                                       FlowTreeView.minimumZoom), FlowTreeView.maximumZoom)
        documentView.updateSize()
        let clip = scroll.contentView.bounds
        documentView.scroll(clipTo: NSPoint(x: content.midX - clip.width / 2, y: content.midY - clip.height / 2))
        onZoomChanged?()
    }

    @objc private func liveZoomEnded() {
        documentView.updateSize()
        onZoomChanged?()
    }

    override func layout() {
        super.layout()
        documentView.updateSize()
        placeSelectionBar()
    }

    /// The flow's tools, for the bar at the bottom of the window.
    /// Runs the planned interactions; it sits in the window's title bar.
    private(set) lazy var simulatorButton: StudioTitlebarButton = {
        let simulator = StudioTitlebarButton.icon("play.fill", "Simulator: run the planned interactions", target: self, action: #selector(openSimulator))
        simulator.identifier = NSUserInterfaceItemIdentifier("flow.simulator")
        simulator.contentTintColor = StudioTheme.accentFill
        return simulator
    }()

    func makeTools() -> [NSView] {
        let variables = StudioTitlebarButton.icon("x.squareroot", "Variables: their initial values", target: self, action: #selector(editVariables(_:)))
        variables.identifier = NSUserInterfaceItemIdentifier("flow.variables")
        return [
            StudioTitlebarButton.icon("plus.rectangle.portrait", "Add a planned screen", target: self, action: #selector(addScreen as () -> Void)),
            variables,
            StudioTitlebarButton.icon("rectangle.3.group", "Reset layout", target: self, action: #selector(resetLayout)),
        ]
    }

    private func buildChrome() {
        let bar = NSStackView()
        bar.orientation = .horizontal
        bar.alignment = .centerY
        bar.spacing = 8
        bar.edgeInsets = NSEdgeInsets(top: 0, left: 14, bottom: 0, right: 14)
        let icon = NSImageView(image: NSImage(systemSymbolName: "rectangle.connected.to.line.below", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold)) ?? NSImage())
        icon.contentTintColor = StudioTheme.accent
        bar.addArrangedSubview(icon)
        bar.addArrangedSubview(StudioTheme.label("User flow", size: 11.5, weight: .semibold, color: StudioTheme.textSecondary))
        bar.addArrangedSubview(summary)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        bar.addArrangedSubview(spacer)
        for (title, color, dashed, help) in [
            ("Navigation", UserFlowDocumentView.navigationColor, false, "A NavigationLink, sheet, cover, popover or destination"),
            ("Action", UserFlowDocumentView.actionColor, false, "An event whose calls build the next screen"),
            ("Back", UserFlowDocumentView.backColor, true, "To a screen in the same or an earlier column"),
            ("Planned", UserFlowDocumentView.plannedColor, true, "Designed here, not in the code yet"),
            ("Dismiss", UserFlowDocumentView.dismissColor, true, "A planned Dismiss: back to the screens that lead here"),
        ] {
            let swatch = LegendLine(color: color, dashed: dashed)
            swatch.widthAnchor.constraint(equalToConstant: 18).isActive = true
            swatch.heightAnchor.constraint(equalToConstant: 8).isActive = true
            let item = NSStackView(views: [swatch, StudioTheme.label(title, size: 10.5, color: StudioTheme.textTertiary)])
            item.orientation = .horizontal
            item.spacing = 5
            item.toolTip = help
            bar.addArrangedSubview(item)
            bar.setVisibilityPriority(.detachOnlyIfNecessary, for: item)
            item.setContentCompressionResistancePriority(.init(2), for: .horizontal)
        }
        let divider = NSView()
        divider.wantsLayer = true
        divider.isHidden = true  // the bar sits on the canvas
        scroll.documentView = documentView
        scroll.hasHorizontalScroller = true
        scroll.allowsMagnification = true
        scroll.minMagnification = FlowTreeView.minimumZoom
        scroll.maxMagnification = FlowTreeView.maximumZoom
        emptyLabel.font = StudioTheme.font(14, .medium)
        emptyLabel.textColor = StudioTheme.textTertiary
        emptyLabel.alignment = .center
        emptyLabel.isHidden = true
        for view in [bar, divider, scroll, emptyLabel] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        let trailing = scroll.trailingAnchor.constraint(equalTo: trailingAnchor)
        scrollTrailing = trailing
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
            emptyLabel.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            emptyLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 460),
        ])
    }
}

/// A short line in the legend, solid or dashed.
private final class LegendLine: NSView {
    let color: NSColor
    let dashed: Bool
    init(color: NSColor, dashed: Bool) {
        self.color = color
        self.dashed = dashed
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath()
        path.move(to: NSPoint(x: 0, y: bounds.midY))
        path.line(to: NSPoint(x: bounds.maxX, y: bounds.midY))
        path.lineWidth = 2
        if dashed { path.setLineDash([3, 3], count: 2, phase: 0) }
        color.setStroke()
        path.stroke()
    }
}

/// The cards and arrows of the Flow view.
@MainActor
final class UserFlowDocumentView: PanningDocumentView {
    static let navigationColor = StudioTheme.vivid(0x22D3EE)
    static let actionColor = StudioTheme.accent
    static let backColor = StudioTheme.vivid(0x9AA1AE)
    static let plannedColor = StudioTheme.pink
    /// A planned way back: between the way-back gray and the planned purple.
    static let dismissColor = StudioTheme.blend(backColor, with: plannedColor, 0.45)

    var onNodeSelected: ((String) -> Void)?
    var onEventOpened: ((String) -> Void)?
    var colorForModule: ((String) -> NSColor)?
    /// Cards were moved by hand: each moved card's top-left corner, in the flow's own coordinates.
    var onCardsMoved: (([String: CGPoint]) -> Void)?
    /// An event's or an action's port was dragged onto a screen's card: plan a link, or point the action there.
    var onLinkRequested: ((String, String) -> Void)?
    /// Delete was pressed on a planned item.
    var onDeleteRequested: ((String) -> Void)?
    var onManageRequested: ((String, UserFlowView.InteractionCommand) -> Bool)?
    /// The selection changed.
    var onSelectionChanged: ((String?) -> Void)?
    /// The selection changed, or what is selected may have moved.
    var onSelectionMoved: (() -> Void)?
    /// A chip of the library was dropped at a point of this view: whether it was taken.
    var onLibraryDrop: ((FlowLibraryItem, NSPoint) -> Bool)?
    /// A or the "+" button asks for the Quick Add menu: with nothing selected, at the pointer when it is over the
    /// view, else (`nil`) where the selection's button is or in the middle of what shows.
    var onQuickAddRequested: ((NSPoint?) -> Void)?
    /// A press started on the view.
    var onPointerDown: (() -> Void)?
    /// The context menu of a screen, event or step under a right-click.
    var contextMenuProvider: ((String) -> NSMenu?)?
    /// Resolves a chip id against this window's built-in and user catalog.
    var libraryItemProvider: ((String) -> FlowLibraryItem?)?

    /// Where a chip of the library would go.
    enum LibraryDropTarget: Equatable {
        /// A template's card, with its top-left corner at this point of the view.
        case canvas(NSPoint)
        /// A screen that a trigger, or a new button holding an action, would go on.
        case screen(String)
        /// An event an action would join, or a planned event whose kind a trigger would change.
        case event(String)
        /// A condition, an Else row or a delay whose branch a step would join.
        case step(String)
    }
    /// Where the chip being dragged over the view would go, and the chip.
    private(set) var libraryHover: LibraryDropTarget?
    private var hoverItem: FlowLibraryItem?

    /// A link being dragged out of an event's or an action's port: where the pointer is and the card under it.
    struct PendingLink: Equatable {
        /// The event or the action whose port it leaves.
        let source: String
        var point: NSPoint
        var target: String?
    }
    private(set) var pendingLink: PendingLink?
    /// The event or action whose port the press started on.
    private var linkingSource: (id: String, start: NSPoint)?
    /// Room around the flow, so the view moves every way even when the flow fits.
    static let padding: CGFloat = 1000
    /// The selected screen or event.
    var selectedID: String? {
        didSet {
            guard selectedID != oldValue else { return }
            needsDisplay = true
            onSelectionChanged?(selectedID)
            onSelectionMoved?()
        }
    }
    private var flow = UserFlow()
    /// The columns as the flow lays them out, before the cards moved by hand.
    private var baseLayout = UserFlowLayout.Result()
    /// The cards moved by hand.
    private(set) var positions: [String: CGPoint] = [:]
    /// What is drawn: the base layout with the moved cards, shifted by ``padding``.
    private var layoutResult = UserFlowLayout.Result()
    /// The card being moved, and where it was when the press started.
    private var draggedCard: (id: String, origin: CGPoint)?
    /// Each event's screen.
    private var screenOfEvent: [String: String] = [:]
    /// Each step, and the screen of its event.
    private var steps: [String: (step: UserFlow.Step, screen: String)] = [:]
    private var sourceEventIDs: Set<String> = []
    private var hiddenSourceEvents: Set<String> = []
    private var sourceVisibilityOverrides: [String: Bool] = [:]
    /// Keep the overview compact when a trigger leads into a large call chain.
    private static let initialSourceRowsPerCard = 12
    private var screenNames: [String: String] = [:]
    /// The events a transition found in the code leaves.
    private var leadsSomewhere = Set<String>()

    var contentSize: CGSize { layoutResult.size }

    /// What the cards and the App start node cover, in this view's coordinates.
    var contentFrame: NSRect {
        var frame = layoutResult.launch ?? .null
        for card in layoutResult.cards.values { frame = frame.union(card) }
        return frame.isNull ? NSRect(x: Self.padding, y: Self.padding, width: 0, height: 0) : frame
    }

    /// The base layout with the moved cards, in this view's coordinates.
    private func relayout() {
        let shift = Self.padding
        var result = UserFlowLayout.Result()
        result.size = baseLayout.size
        result.launch = baseLayout.launch?.offsetBy(dx: shift, dy: shift)
        for screen in flow.screens {
            guard let base = baseLayout.cards[screen.id] else { continue }
            let origin = positions[screen.id] ?? base.origin
            let dx = origin.x - base.minX + shift, dy = origin.y - base.minY + shift
            result.cards[screen.id] = base.offsetBy(dx: dx, dy: dy)
            for event in screen.events {
                if let row = baseLayout.events[event.id] { result.events[event.id] = row.offsetBy(dx: dx, dy: dy) }
                for step in displayedSteps(of: event) {
                    if let row = baseLayout.steps[step.id] { result.steps[step.id] = row.offsetBy(dx: dx, dy: dy) }
                }
            }
        }
        layoutResult = result
        updateSize()
        needsDisplay = true
        onSelectionMoved?()
    }

    /// The top of the highest card: the arrows that go over the cards run above it.
    private var cardsTop: CGFloat { layoutResult.cards.values.map(\.minY).min() ?? Self.padding }

    func setPositions(_ positions: [String: CGPoint]) {
        self.positions = positions
        relayout()
    }

    /// Scrolls to the flow's top left corner.
    func scrollToStart() {
        scroll(clipTo: NSPoint(x: Self.padding, y: Self.padding))
    }

    /// The port on the right edge of the card, level with an event's row or the row of an action that opens a
    /// screen, where links start; other steps have none.
    func portFrame(of id: String) -> NSRect? {
        let row: NSRect, screen: String
        if let eventRow = layoutResult.events[id], let eventScreen = screenOfEvent[id] {
            (row, screen) = (eventRow, eventScreen)
        } else if let step = steps[id], step.step.action?.kind.takesTarget == true, let stepRow = layoutResult.steps[id] {
            (row, screen) = (stepRow, step.screen)
        } else {
            return nil
        }
        guard let card = layoutResult.cards[screen] else { return nil }
        return NSRect(x: card.maxX - 5, y: row.midY - 5, width: 10, height: 10)
    }

    /// The screen whose card is under `point`.
    private func card(at point: NSPoint) -> String? {
        flow.screens.last { layoutResult.cards[$0.id]?.contains(point) == true }?.id
    }

    override func beginItemDrag(at point: NSPoint) -> Bool {
        linkingSource = nil
        draggedCard = nil
        // The nearest port within reach: rows of steps are close together.
        var best: (id: String, port: NSRect, distance: CGFloat)?
        for id in Array(screenOfEvent.keys) + Array(steps.keys) {
            guard let port = portFrame(of: id), port.insetBy(dx: -5, dy: -5).contains(point) else { continue }
            let distance = abs(port.midY - point.y)
            if best == nil || distance < best!.distance { best = (id, port, distance) }
        }
        if let best {
            linkingSource = (best.id, NSPoint(x: best.port.midX, y: best.port.midY))
            return true
        }
        guard let id = flow.screens.first(where: { layoutResult.cards[$0.id]?.contains(point) == true })?.id,
              let card = layoutResult.cards[id] else { return false }
        draggedCard = (id, CGPoint(x: card.minX - Self.padding, y: card.minY - Self.padding))
        return true
    }

    override func dragItem(by offset: CGSize) {
        if let linking = linkingSource {
            // Where the pointer is, so the link stays under it when the view scrolls during the drag.
            let point = pointerInWindow.map { convert($0, from: nil) } ?? NSPoint(x: linking.start.x + offset.width, y: linking.start.y + offset.height)
            pendingLink = PendingLink(source: linking.id, point: point, target: card(at: point))
            autoscroll(to: point)
            needsDisplay = true
            return
        }
        guard let dragged = draggedCard else { return }
        // Kept inside the room around the flow.
        let limit = Self.padding - 20
        positions[dragged.id] = CGPoint(x: max(-limit, dragged.origin.x + offset.width), y: max(-limit, dragged.origin.y + offset.height))
        relayout()
    }

    override func endItemDrag() {
        if let link = pendingLink {
            pendingLink = nil
            linkingSource = nil
            needsDisplay = true
            if let target = link.target { onLinkRequested?(link.source, target) }
            return
        }
        linkingSource = nil
        draggedCard = nil
        onCardsMoved?(positions)
        window?.invalidateCursorRects(for: self)
    }

    func setFlow(_ flow: UserFlow, positions: [String: CGPoint] = [:]) {
        self.flow = flow
        updateSourceVisibility()
        baseLayout = UserFlowLayout.layout(flow, hidingSourceOf: hiddenSourceEvents)
        self.positions = positions.filter { id, _ in flow.screens.contains { $0.id == id } }
        relayout()
        screenOfEvent = [:]
        steps = [:]
        screenNames = [:]
        for screen in flow.screens {
            screenNames[screen.id] = screen.name
            for event in screen.events {
                screenOfEvent[event.id] = screen.id
                for step in event.displayedSteps { steps[step.id] = (step, screen.id) }
            }
        }
        leadsSomewhere = Set(flow.transitions.filter { $0.link == nil }.map(\.event))
        if let selected = selectedID, cardFrame(of: selected) == nil, eventFrame(of: selected) == nil, stepFrame(of: selected) == nil {
            selectedID = nil
        }
        updateSize()
        needsDisplay = true
    }

    private func updateSourceVisibility() {
        sourceEventIDs = []
        hiddenSourceEvents = []
        for screen in flow.screens {
            var remaining = Self.initialSourceRowsPerCard
            for event in screen.events where !event.sourceSteps.isEmpty {
                sourceEventIDs.insert(event.id)
                let initiallyVisible = event.sourceSteps.count <= remaining
                if initiallyVisible { remaining -= event.sourceSteps.count }
                if !(sourceVisibilityOverrides[event.id] ?? initiallyVisible) { hiddenSourceEvents.insert(event.id) }
            }
        }
        sourceVisibilityOverrides = sourceVisibilityOverrides.filter { sourceEventIDs.contains($0.key) }
    }

    private func displayedSteps(of event: UserFlow.Event) -> [UserFlow.Step] {
        showsSourceSteps(of: event.id) ? event.displayedSteps : event.visiblePlannedSteps
    }

    func showsSourceSteps(of id: String) -> Bool {
        sourceEventIDs.contains(id) && !hiddenSourceEvents.contains(id)
    }

    func toggleSourceSteps(of id: String) {
        guard sourceEventIDs.contains(id) else { return }
        let show = !showsSourceSteps(of: id)
        sourceVisibilityOverrides[id] = show
        if show { hiddenSourceEvents.remove(id) } else { hiddenSourceEvents.insert(id) }
        baseLayout = UserFlowLayout.layout(flow, hidingSourceOf: hiddenSourceEvents)
        relayout()
        if let selectedID, let selected = steps[selectedID]?.step, selected.event == id, !selected.isPlanned, !show {
            self.selectedID = id
            onNodeSelected?(id)
        }
    }

    func updateSize() {
        let visible = enclosingScrollView.map { $0.contentView.bounds.size } ?? bounds.size
        let content = contentFrame
        let size = NSSize(width: max(visible.width, content.maxX + Self.padding), height: max(visible.height, content.maxY + Self.padding))
        if frame.size != size { setFrameSize(size) }
    }

    func cardFrame(of id: String) -> NSRect? { layoutResult.cards[id] }

    /// A top-left corner, in the flow's coordinates, for a new card of `size`: near the middle of what shows, moved
    /// down, then right, until it covers no card; past the content on the right when nothing near is free.
    func freeOrigin(for size: CGSize) -> CGPoint {
        let visible = visibleRect
        let content = contentFrame
        let center = visible.isEmpty ? NSPoint(x: content.maxX + UserFlowLayout.columnGap / 2 + size.width / 2, y: content.midY)
            : NSPoint(x: visible.midX, y: visible.midY)
        let start = NSPoint(x: center.x - size.width / 2, y: max(visible.isEmpty ? content.minY : visible.minY + 20, center.y - size.height / 2))
        let cards = Array(layoutResult.cards.values)
        func isFree(_ origin: NSPoint) -> Bool {
            let frame = NSRect(origin: origin, size: size).insetBy(dx: -UserFlowLayout.rowGap / 2, dy: -UserFlowLayout.rowGap / 2)
            return !cards.contains { $0.intersects(frame) }
        }
        var found: NSPoint?
        search: for column in 0..<6 {
            for row in 0..<16 {
                let origin = NSPoint(x: start.x + CGFloat(column) * (size.width + UserFlowLayout.rowGap), y: start.y + CGFloat(row) * 40)
                if isFree(origin) {
                    found = origin
                    break search
                }
            }
        }
        return flowOrigin(of: found ?? NSPoint(x: content.maxX + UserFlowLayout.columnGap / 2, y: content.minY))
    }
    func eventFrame(of id: String) -> NSRect? { layoutResult.events[id] }

    /// The row of a planned step, under its event.
    func stepFrame(of id: String) -> NSRect? { layoutResult.steps[id] }

    /// A point of this view as a card's top-left corner in the flow's coordinates, kept inside the room around the
    /// flow as a dragged card is.
    func flowOrigin(of point: NSPoint) -> CGPoint {
        let limit = Self.padding - 20
        return CGPoint(x: max(-limit, point.x - Self.padding), y: max(-limit, point.y - Self.padding))
    }

    /// Where `item` would go if dropped at `point`: a template anywhere; a trigger on the planned event under it, else
    /// on the screen under it; an action on the event under it (or the event of the step under it), else on the
    /// screen under it; `nil` on empty canvas.
    func libraryDropTarget(for item: FlowLibraryItem, at point: NSPoint) -> LibraryDropTarget? {
        guard case .screen = item.content else {
            guard var id = self.item(at: point) else { return nil }
            if let step = steps[id] {
                // A step joins the branch under the pointer: the row itself when it holds steps, else the one it is in.
                if item.stepContent != nil, let holder = branchRow(of: id) { return .step(holder) }
                id = step.step.event
            }
            guard let screen = screenOfEvent[id] else { return .screen(id) }
            if item.prefab != nil { return .screen(screen) }
            if item.stepContent != nil { return .event(id) }
            return FlowDesign.isPlanned(id) ? .event(id) : .screen(screen)
        }
        return .canvas(point)
    }

    /// The row whose branch a step added at `id` joins: a condition, an Else row or a delay is its own; an action's is
    /// the row it is indented under; `nil` for an action at the top of its event's steps.
    func branchRow(of id: String) -> String? {
        guard let step = steps[id]?.step, step.isPlanned else { return nil }
        if step.action == nil { return id }
        guard step.depth > 0, let list = flow.event(step.event)?.steps, let index = list.firstIndex(where: { $0.id == id }) else { return nil }
        // Walk up to the nearest row one level out.
        var position = index - 1
        while position >= 0 {
            if list[position].depth == step.depth - 1 { return list[position].id }
            position -= 1
        }
        return nil
    }

    /// Marks where `item`, dragged over `point`, would go; whether it would go anywhere.
    @discardableResult
    func updateLibraryHover(_ item: FlowLibraryItem, at point: NSPoint) -> Bool {
        let target = libraryDropTarget(for: item, at: point)
        if target != libraryHover || item != hoverItem {
            libraryHover = target
            hoverItem = target == nil ? nil : item
            needsDisplay = true
        }
        return target != nil
    }

    func clearLibraryHover() {
        guard libraryHover != nil || hoverItem != nil else { return }
        libraryHover = nil
        hoverItem = nil
        needsDisplay = true
    }

    // MARK: Dropping chips of the library

    private func libraryItem(_ sender: NSDraggingInfo) -> FlowLibraryItem? {
        guard let id = sender.draggingPasteboard.string(forType: FlowLibrary.pasteboardTypeName) else { return nil }
        return libraryItemProvider?(id) ?? FlowLibrary.item(id: id)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let item = libraryItem(sender) else { return [] }
        let point = convert(sender.draggingLocation, from: nil)
        autoscroll(to: point)
        return updateLibraryHover(item, at: point) ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { clearLibraryHover() }

    override func draggingEnded(_ sender: NSDraggingInfo) { clearLibraryHover() }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { clearLibraryHover() }
        guard let item = libraryItem(sender) else { return false }
        return onLibraryDrop?(item, convert(sender.draggingLocation, from: nil)) ?? false
    }

    /// The step, the event or, failing those, the screen under `point`.
    func item(at point: NSPoint) -> String? {
        for screen in flow.screens {
            guard let card = layoutResult.cards[screen.id], card.contains(point) else { continue }
            for event in screen.events {
                if layoutResult.events[event.id]?.contains(point) == true { return event.id }
                // A step's row is indented: the space left of it belongs to it too.
                if let step = displayedSteps(of: event).first(where: { step in
                    layoutResult.steps[step.id].map { $0.minY <= point.y && point.y < $0.maxY } == true
                }) {
                    return step.id
                }
            }
            return screen.id
        }
        return nil
    }

    /// Keeps the end of a dragged link in view.
    private func autoscroll(to point: NSPoint) {
        guard let clip = enclosingScrollView?.contentView.bounds, !clip.insetBy(dx: 20, dy: 20).contains(point) else { return }
        scrollToVisible(NSRect(x: point.x - 30, y: point.y - 30, width: 60, height: 60))
    }

    /// The card that is selected, or that has what is.
    var cardOfSelection: NSRect? {
        guard let id = selectedID else { return nil }
        return layoutResult.cards[id] ?? (screenOfEvent[id] ?? steps[id]?.screen).flatMap { layoutResult.cards[$0] }
    }

    /// The diameter of the "+" button on the selection.
    static let quickAddButtonSize: CGFloat = 18

    /// The "+" button that opens the Quick Add menu for the selection: on the top-right corner of a selected card, at
    /// the right end of a selected event's or step's row; `nil` with nothing selected.
    var quickAddButtonFrame: NSRect? {
        guard let id = selectedID else { return nil }
        let size = Self.quickAddButtonSize
        if let card = layoutResult.cards[id] {
            let corner = size + 2
            return NSRect(x: card.maxX - corner / 2, y: card.minY - corner / 2, width: corner, height: corner)
        }
        guard let row = layoutResult.events[id] ?? layoutResult.steps[id] else { return nil }
        return NSRect(x: row.maxX - size - 4, y: row.midY - size / 2, width: size, height: size)
    }

    /// The disclosure before the Quick Add button and the event's port.
    func sourceDisclosureFrame(of id: String) -> NSRect? {
        guard sourceEventIDs.contains(id), let row = layoutResult.events[id] else { return nil }
        let size: CGFloat = 18
        let trailing: CGFloat = selectedID == id ? Self.quickAddButtonSize + 8 : 6
        return NSRect(x: row.maxX - trailing - size, y: row.midY - size / 2, width: size, height: size)
    }

    /// Whether `event` is the Quick Add key: A with no modifier.
    static func isQuickAddKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        return modifiers.isEmpty && !event.isARepeat && event.charactersIgnoringModifiers?.lowercased() == "a"
    }

    override func mouseDown(with event: NSEvent) {
        onPointerDown?()
        super.mouseDown(with: event)
    }

    /// The context menu at `point`: what is under it is selected, and its menu returned; `nil` on empty canvas or for
    /// what has no menu.
    func contextMenu(at point: NSPoint) -> NSMenu? {
        guard let id = item(at: point), let menu = contextMenuProvider?(id) else { return nil }
        if selectedID != id {
            selectedID = id
            onNodeSelected?(id)
        }
        return menu
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        onPointerDown?()
        return contextMenu(at: convert(event.locationInWindow, from: nil))
    }

    /// Delete and Forward Delete remove the selected planned item (a screen, an event or a step); real ones stay. A
    /// opens the Quick Add menu.
    override func keyDown(with event: NSEvent) {
        if Self.isQuickAddKey(event) {
            // Typing in a field is not a command.
            guard !(window?.firstResponder is NSText) else { return super.keyDown(with: event) }
            var point: NSPoint?
            if selectedID == nil, let window {
                let pointer = convert(window.mouseLocationOutsideOfEventStream, from: nil)
                if visibleRect.contains(pointer) { point = pointer }
            }
            onQuickAddRequested?(point)
            return
        }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if let id = selectedID, !(window?.firstResponder is NSText) {
            let command: UserFlowView.InteractionCommand?
            switch (event.charactersIgnoringModifiers?.lowercased(), modifiers, event.keyCode) {
            case ("d", .command, _): command = .duplicate
            case ("r", .command, _): command = .rename
            case ("d", [], _): command = .disable
            case (_, [], 36), (_, [], 76): command = .collapse
            default: command = nil
            }
            if let command, onManageRequested?(id, command) == true { return }
        }
        guard event.keyCode == 51 || event.keyCode == 117 else { return super.keyDown(with: event) }
        guard let id = selectedID, FlowDesign.isPlanned(id), FlowDesign.owner(ofBranch: id)?.id == nil else { return NSSound.beep() }
        onDeleteRequested?(id)
    }

    override func click(at point: NSPoint, count: Int = 1) {
        if let button = quickAddButtonFrame, button.insetBy(dx: -3, dy: -3).contains(point) {
            onQuickAddRequested?(nil)
            return
        }
        guard let id = item(at: point) else {
            selectedID = nil
            return
        }
        if sourceDisclosureFrame(of: id)?.contains(point) == true {
            toggleSourceSteps(of: id)
            return
        }
        if count == 2, steps[id] != nil, onManageRequested?(id, .collapse) == true { return }
        if count == 2, screenOfEvent[id] != nil {
            onEventOpened?(id)
            return
        }
        selectedID = id
        onNodeSelected?(id)
    }

    // MARK: Drawing

    static func eventSymbol(_ kind: String) -> String {
        if SwiftDeclaration.navigationEvents.contains(kind) { return "arrow.right.square" }
        switch kind {
        case "onAppear", "onDisappear", "task": return "clock"
        case "onTimer": return "timer"
        case "onDrag": return "hand.draw"
        case "onScroll": return "scroll"
        case "onChange", "onReceive", "refreshable", "onOpenURL": return "arrow.triangle.2.circlepath"
        case "onSubmit", "onCommit": return "return"
        default: return "hand.tap"
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        StudioTheme.canvas.setFill()
        dirtyRect.fill()
        StudioTheme.gridDot.setFill()
        let step: CGFloat = 24
        var y = floor(dirtyRect.minY / step) * step
        while y < dirtyRect.maxY {
            var x = floor(dirtyRect.minX / step) * step
            while x < dirtyRect.maxX {
                NSRect(x: x, y: y, width: 1.5, height: 1.5).fill()
                x += step
            }
            y += step
        }
        for screen in flow.screens {
            guard let card = layoutResult.cards[screen.id], card.insetBy(dx: -8, dy: -8).intersects(dirtyRect) else { continue }
            drawCard(screen, in: card, dirty: dirtyRect)
        }
        drawLaunch()
        drawStartBadge()
        drawPendingLink()
        drawLibraryHover()
        // Arrows over the cards, so a way back that crosses a card still shows.
        // Events of one screen that reach the same screen the same way share one label.
        var labeled = Set<String>()
        for transition in flow.transitions {
            let key = [transition.from, transition.to, transition.via.last ?? ""].joined(separator: "\u{1F}")
            drawArrow(transition, in: dirtyRect, labeled: labeled.insert(key).inserted)
        }
        drawQuickAddButton(in: dirtyRect)
    }

    /// The "+" button on the selection, over everything else.
    private func drawQuickAddButton(in dirtyRect: NSRect) {
        guard let button = quickAddButtonFrame, button.insetBy(dx: -4, dy: -4).intersects(dirtyRect) else { return }
        // A ring of the canvas around it sets it apart from the card's edge.
        StudioTheme.canvas.setFill()
        NSBezierPath(ovalIn: button.insetBy(dx: -2, dy: -2)).fill()
        Self.plannedColor.setFill()
        NSBezierPath(ovalIn: button).fill()
        let arm = button.width * 0.24
        let plus = NSBezierPath()
        plus.move(to: NSPoint(x: button.midX - arm, y: button.midY))
        plus.line(to: NSPoint(x: button.midX + arm, y: button.midY))
        plus.move(to: NSPoint(x: button.midX, y: button.midY - arm))
        plus.line(to: NSPoint(x: button.midX, y: button.midY + arm))
        plus.lineWidth = 2
        plus.lineCapStyle = .round
        StudioTheme.canvas.setStroke()
        plus.stroke()
    }

    private func drawCard(_ screen: UserFlow.Screen, in card: NSRect, dirty: NSRect) {
        let selected = selectedID == screen.id
        if selected {
            StudioTheme.accent.withAlphaComponent(0.22).setFill()
            NSBezierPath(roundedRect: card.insetBy(dx: -5, dy: -5), xRadius: 16, yRadius: 16).fill()
        }
        let shape = NSBezierPath(roundedRect: card, xRadius: 12, yRadius: 12)
        (screen.isPlanned ? StudioTheme.blend(StudioTheme.node, with: Self.plannedColor, 0.07) : StudioTheme.node).setFill()
        shape.fill()
        shape.lineWidth = selected ? 2 : (screen.isPlanned ? 1.4 : 1)
        if screen.isPlanned { shape.setLineDash([6, 4], count: 2, phase: 0) }
        (selected ? StudioTheme.accent : (screen.isPlanned ? Self.plannedColor.withAlphaComponent(0.8) : StudioTheme.border)).setStroke()
        shape.stroke()
        let moduleColor = screen.isPlanned ? Self.plannedColor : (screen.module.flatMap { colorForModule?($0) } ?? StudioTheme.neutralNode)
        // Header: the screen's name and module.
        if let icon = NSImage(systemSymbolName: "rectangle.portrait", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .semibold))?.tinted(moduleColor) {
            icon.draw(in: NSRect(x: card.minX + 14, y: card.minY + 26 - icon.size.height / 2, width: icon.size.width, height: icon.size.height))
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        (screen.name as NSString).draw(in: NSRect(x: card.minX + 36, y: card.minY + 17, width: card.width - 110, height: 18),
                                       withAttributes: [.font: StudioTheme.font(13.5, .semibold), .foregroundColor: StudioTheme.textPrimary,
                                                        .paragraphStyle: paragraph])
        if let module = screen.module ?? (screen.isPlanned ? "Planned" : nil) {
            let attributes: [NSAttributedString.Key: Any] = [.font: StudioTheme.font(10, .semibold), .foregroundColor: moduleColor]
            let size = (module as NSString).size(withAttributes: attributes)
            let tag = NSRect(x: card.maxX - size.width - 26, y: card.minY + 18, width: size.width + 12, height: 16)
            moduleColor.withAlphaComponent(0.14).setFill()
            NSBezierPath(roundedRect: tag, xRadius: 8, yRadius: 8).fill()
            (module as NSString).draw(at: NSPoint(x: tag.minX + 6, y: tag.midY - size.height / 2), withAttributes: attributes)
        }
        StudioTheme.hairline.setFill()
        NSRect(x: card.minX + 1, y: card.minY + UserFlowLayout.headerHeight - 8, width: card.width - 2, height: 1).fill()
        if screen.events.isEmpty {
            ("No events" as NSString).draw(at: NSPoint(x: card.minX + 16, y: card.minY + UserFlowLayout.headerHeight + 6),
                                           withAttributes: [.font: StudioTheme.font(11.5), .foregroundColor: StudioTheme.textTertiary])
        }
        for event in screen.events {
            guard let row = layoutResult.events[event.id] else { continue }
            if showsSourceSteps(of: event.id) {
                drawSteps(event.sourceSteps, in: card, beside: row, dirty: dirty, tint: StudioTheme.textSecondary)
            }
            drawSteps(event.visiblePlannedSteps, in: card, beside: row, dirty: dirty, tint: Self.plannedColor)
            guard row.maxY >= dirty.minY, row.minY <= dirty.maxY else { continue }
            let isSelected = selectedID == event.id
            if isSelected {
                StudioTheme.accentSoft.setFill()
                NSBezierPath(roundedRect: row, xRadius: 6, yRadius: 6).fill()
            }
            let leads = leadsSomewhere.contains(event.id)
            let navigates = SwiftDeclaration.navigationEvents.contains(event.kind)
            let tint = event.isPlanned ? Self.plannedColor : (leads ? (navigates ? Self.navigationColor : Self.actionColor) : StudioTheme.textTertiary)
            if let icon = NSImage(systemSymbolName: Self.eventSymbol(event.kind), accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 10.5, weight: .semibold))?.tinted(tint) {
                icon.draw(in: NSRect(x: row.minX + 8, y: row.midY - icon.size.height / 2, width: icon.size.width, height: icon.size.height))
            }
            // The selected row makes room for its "+" button.
            let disclosure = sourceDisclosureFrame(of: event.id)
            let titleEnd = disclosure.map { $0.minX - 3 } ?? (row.maxX - (isSelected ? 28 : 16))
            let status = event.presentation?.disabled == true ? " · Disabled" : (event.presentation?.collapsed == true ? " · …" : "")
            ((event.title + status) as NSString).draw(in: NSRect(x: row.minX + 28, y: row.midY - 8, width: titleEnd - row.minX - 28, height: 16),
                                           withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .medium),
                                                            .foregroundColor: event.isPlanned ? Self.plannedColor
                                                                : (leads ? StudioTheme.textPrimary : StudioTheme.textSecondary),
                                                            .paragraphStyle: paragraph])
            if let disclosure {
                let symbol = showsSourceSteps(of: event.id) ? "chevron.down" : "chevron.right"
                if let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))?.tinted(StudioTheme.textSecondary) {
                    icon.draw(in: NSRect(x: disclosure.midX - icon.size.width / 2, y: disclosure.midY - icon.size.height / 2,
                                         width: icon.size.width, height: icon.size.height))
                }
            }
            // The port the arrow leaves from; an empty one where a link can be dragged out.
            drawPort(NSRect(x: card.maxX - 4, y: row.midY - 4, width: 8, height: 8), filled: leads ? tint : nil,
                     stroke: StudioTheme.textTertiary.withAlphaComponent(0.7))
        }
    }

    private func drawPort(_ port: NSRect, filled: NSColor?, stroke: NSColor) {
        if let filled {
            filled.setFill()
            NSBezierPath(ovalIn: port).fill()
        } else {
            StudioTheme.node.setFill()
            let circle = NSBezierPath(ovalIn: port)
            circle.fill()
            circle.lineWidth = 1.2
            stroke.setStroke()
            circle.stroke()
        }
    }

    /// A chain indented under its event, with a guide and a port for each planned action that opens a screen.
    private func drawSteps(_ rows: [UserFlow.Step], in card: NSRect, beside eventRow: NSRect, dirty: NSRect, tint: NSColor) {
        guard let first = rows.first.flatMap({ layoutResult.steps[$0.id] }),
              let last = rows.last.flatMap({ layoutResult.steps[$0.id] }),
              first.minY < dirty.maxY, last.maxY > dirty.minY else { return }
        if eventRow.maxY < dirty.maxY {
            tint.withAlphaComponent(0.3).setFill()
            NSRect(x: eventRow.minX + 11, y: max(first.minY, dirty.minY), width: 1,
                   height: max(0, min(last.maxY - 6, dirty.maxY) - max(first.minY, dirty.minY))).fill()
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [.font: StudioTheme.font(11, .medium),
                                                         .foregroundColor: tint, .paragraphStyle: paragraph]
        let name: (String) -> String? = { [screenNames] in screenNames[$0] }
        for step in rows {
            // Only the rows that show: a long chain is drawn a screenful at a time.
            guard let row = layoutResult.steps[step.id], row.maxY >= dirty.minY, row.minY <= dirty.maxY else { continue }
            if selectedID == step.id {
                StudioTheme.accentSoft.setFill()
                NSBezierPath(roundedRect: row, xRadius: 5, yRadius: 5).fill()
            }
            let isCondition = switch step.kind {
            case .condition, .otherwise: true
            case .source(let kind, _): kind != .action
            default: false
            }
            // A step of the source reads in gray; what the user plans, in its block's color.
            let isSource = if case .source = step.kind { true } else { false }
            let ink = isCondition ? StudioTheme.conditionInk : (isSource ? tint : StudioTheme.actionInk)
            if selectedID != step.id {
                (isCondition ? StudioTheme.conditionBlock : StudioTheme.actionBlock).setFill()
                NSBezierPath(roundedRect: row.insetBy(dx: 0, dy: 1), xRadius: 5, yRadius: 5).fill()
            }
            let symbol: String
            var textAttributes = attributes
            textAttributes[.foregroundColor] = ink
            if step.isDisabled { textAttributes[.foregroundColor] = StudioTheme.textTertiary }
            switch step.kind {
            case .action(let action):
                symbol = action.kind.symbol
            case .condition:
                symbol = "arrow.triangle.branch"
                textAttributes[.font] = StudioTheme.font(11, .semibold)
            case .otherwise, .onComplete:
                symbol = "arrow.turn.down.right"
                textAttributes[.font] = StudioTheme.font(11, .semibold)
            case .loop:
                symbol = FlowLogic.loop.symbol
            case .animate:
                symbol = FlowLogic.animate.symbol
            case .delay:
                symbol = "timer"
                textAttributes[.font] = StudioTheme.font(11, .semibold)
            case .source(let kind, _):
                symbol = kind.symbol
                if kind != .action { textAttributes[.font] = StudioTheme.font(11, .semibold) }
            }
            if let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 9.5, weight: .semibold))?.tinted(isSource && !isCondition ? StudioTheme.actionInk : ink) {
                icon.draw(in: NSRect(x: row.minX + 4, y: row.midY - icon.size.height / 2, width: icon.size.width, height: icon.size.height))
            }
            let textWidth = row.width - (selectedID == step.id ? 24 + Self.quickAddButtonSize + 6 : 24)
            let status = step.presentation?.collapsed == true ? " · …" : (step.presentation?.comment == nil ? "" : " · 💬")
            let text = step.text(screenName: name, functions: flow.functions, compact: true) + status
            (text as NSString).draw(in: NSRect(x: row.minX + 22, y: row.midY - 7.5, width: textWidth, height: 16),
                                    withAttributes: textAttributes)
            if let action = step.action, action.kind.takesTarget {
                drawPort(NSRect(x: card.maxX - 4, y: row.midY - 4, width: 8, height: 8),
                         filled: action.target.flatMap { screenNames[$0] } != nil ? Self.plannedColor : nil,
                         stroke: Self.plannedColor.withAlphaComponent(0.8))
            }
        }
    }

    /// The link being dragged out of a port, and the card it would end at.
    private func drawPendingLink() {
        guard let link = pendingLink, let port = portFrame(of: link.source) else { return }
        if let target = link.target, let card = layoutResult.cards[target] {
            Self.plannedColor.withAlphaComponent(0.18).setFill()
            NSBezierPath(roundedRect: card.insetBy(dx: -6, dy: -6), xRadius: 16, yRadius: 16).fill()
        }
        let start = NSPoint(x: port.midX, y: port.midY)
        let path = NSBezierPath()
        path.move(to: start)
        let bend = max(40, abs(link.point.x - start.x) * 0.5)
        path.curve(to: link.point, controlPoint1: NSPoint(x: start.x + bend, y: start.y),
                   controlPoint2: NSPoint(x: link.point.x - bend, y: link.point.y))
        path.lineWidth = 2
        path.setLineDash([7, 4], count: 2, phase: 0)
        Self.plannedColor.setStroke()
        path.stroke()
        Self.plannedColor.setFill()
        NSBezierPath(ovalIn: NSRect(x: link.point.x - 4, y: link.point.y - 4, width: 8, height: 8)).fill()
    }

    /// Where the chip being dragged would go: the card or the planned event it would join, or the outline of the
    /// template's card.
    private func drawLibraryHover() {
        guard let target = libraryHover else { return }
        switch target {
        case .screen(let id):
            guard let card = layoutResult.cards[id] else { return }
            Self.plannedColor.withAlphaComponent(0.18).setFill()
            NSBezierPath(roundedRect: card.insetBy(dx: -6, dy: -6), xRadius: 16, yRadius: 16).fill()
        case .event(let id), .step(let id):
            guard let row = layoutResult.events[id] ?? layoutResult.steps[id] else { return }
            let shape = NSBezierPath(roundedRect: row, xRadius: 6, yRadius: 6)
            Self.plannedColor.withAlphaComponent(0.22).setFill()
            shape.fill()
            shape.lineWidth = 1.4
            Self.plannedColor.setStroke()
            shape.stroke()
        case .canvas(let point):
            guard let template = hoverItem?.screenTemplate else { return }
            let card = NSRect(x: point.x, y: point.y, width: UserFlowLayout.cardWidth,
                              height: UserFlowLayout.cardHeight(eventCount: template.events.count))
            let shape = NSBezierPath(roundedRect: card, xRadius: 12, yRadius: 12)
            Self.plannedColor.withAlphaComponent(0.10).setFill()
            shape.fill()
            shape.lineWidth = 1.4
            shape.setLineDash([6, 4], count: 2, phase: 0)
            Self.plannedColor.withAlphaComponent(0.8).setStroke()
            shape.stroke()
            (template.name as NSString).draw(at: NSPoint(x: card.minX + 16, y: card.minY + 17),
                                             withAttributes: [.font: StudioTheme.font(13.5, .semibold), .foregroundColor: Self.plannedColor])
        }
    }

    /// An arrow from the App start node: to a screen the code launches, or to the design's start screen.
    struct StartArrow: Equatable {
        let to: String
        /// The design's start screen, which no launch of the code reaches: drawn as planned.
        let isPlanned: Bool
        /// The design chose this screen as the start.
        let isChosen: Bool
        /// The last function on the way, for a launch of the code.
        let via: String?
    }

    /// The arrows the App start node draws, in order: the code's launches, the chosen one marked, then the design's
    /// start screen when no launch reaches it.
    var startArrows: [StartArrow] {
        guard layoutResult.launch != nil else { return [] }
        var arrows: [StartArrow] = []
        for launch in flow.launches where layoutResult.cards[launch.to] != nil && !arrows.contains(where: { $0.to == launch.to }) {
            arrows.append(StartArrow(to: launch.to, isPlanned: false, isChosen: launch.to == flow.startScreen, via: launch.via.last))
        }
        if let start = flow.startScreen, layoutResult.cards[start] != nil, !arrows.contains(where: { $0.to == start }) {
            arrows.append(StartArrow(to: start, isPlanned: true, isChosen: true, via: nil))
        }
        return arrows
    }

    /// The "Start" badge on the start screen's card, across its top edge; `nil` without a start screen.
    var startBadgeFrame: NSRect? {
        guard let start = flow.startScreen, let card = layoutResult.cards[start] else { return nil }
        return NSRect(x: card.minX + 14, y: card.minY - 9, width: 58, height: 18)
    }

    private func drawStartBadge() {
        guard let badge = startBadgeFrame else { return }
        StudioTheme.canvas.setFill()
        NSBezierPath(roundedRect: badge.insetBy(dx: -2, dy: -2), xRadius: badge.height / 2 + 2, yRadius: badge.height / 2 + 2).fill()
        Self.plannedColor.setFill()
        NSBezierPath(roundedRect: badge, xRadius: badge.height / 2, yRadius: badge.height / 2).fill()
        var x = badge.minX + 8
        if let icon = NSImage(systemSymbolName: "flag.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 8.5, weight: .bold))?.tinted(StudioTheme.canvas) {
            icon.draw(in: NSRect(x: x, y: badge.midY - icon.size.height / 2, width: icon.size.width, height: icon.size.height))
            x += icon.size.width + 4
        }
        let attributes: [NSAttributedString.Key: Any] = [.font: StudioTheme.font(10, .bold), .foregroundColor: StudioTheme.canvas]
        let size = ("Start" as NSString).size(withAttributes: attributes)
        ("Start" as NSString).draw(at: NSPoint(x: x, y: badge.midY - size.height / 2), withAttributes: attributes)
    }

    /// The App start node and an arrow to each screen the app starts at: the code's launches, the one the design
    /// chose drawn thicker and labeled `start`, and a planned arrow to a start screen no launch reaches.
    private func drawLaunch() {
        guard let node = layoutResult.launch else { return }
        let launchColor = FlowTreeDocumentView.style(for: .trigger).color
        for arrow in startArrows {
            guard let to = layoutResult.cards[arrow.to] else { continue }
            let color = arrow.isPlanned ? Self.plannedColor : launchColor
            let start = NSPoint(x: node.maxX, y: node.midY), end = NSPoint(x: to.minX, y: to.minY + 26)
            let path = NSBezierPath()
            path.move(to: start)
            var label = NSPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
            if (flow.layers[arrow.to] ?? 0) > 0 {
                // Past the first column: over the top of the cards in between.
                let top = cardsTop - 30
                label = NSPoint(x: (start.x + end.x) / 2, y: top)
                path.curve(to: label, controlPoint1: NSPoint(x: start.x + 70, y: start.y), controlPoint2: NSPoint(x: start.x + 70, y: top))
                path.curve(to: end, controlPoint1: NSPoint(x: end.x - 70, y: top), controlPoint2: NSPoint(x: end.x - 70, y: end.y))
            } else {
                let bend = max(50, (end.x - start.x) * 0.5)
                path.curve(to: end, controlPoint1: NSPoint(x: start.x + bend, y: start.y), controlPoint2: NSPoint(x: end.x - bend, y: end.y))
            }
            path.lineWidth = arrow.isChosen ? 2.6 : 1.8
            if arrow.isPlanned { path.setLineDash([7, 4], count: 2, phase: 0) }
            color.withAlphaComponent(arrow.isChosen ? 0.9 : 0.65).setStroke()
            path.stroke()
            drawHead(at: end, color: color)
            let text = ([arrow.isChosen ? "start" : nil, arrow.via.map { "via " + $0 }] as [String?]).compactMap { $0 }
            if !text.isEmpty { drawPill(text.joined(separator: " · "), at: label, color: arrow.isChosen ? Self.plannedColor : color) }
        }
        let color = launchColor
        let shape = NSBezierPath(roundedRect: node, xRadius: node.height / 2, yRadius: node.height / 2)
        StudioTheme.blend(StudioTheme.node, with: color, 0.12).setFill()
        shape.fill()
        shape.lineWidth = 1.6
        color.withAlphaComponent(0.85).setStroke()
        shape.stroke()
        var x = node.minX + 16
        if let icon = NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))?.tinted(color) {
            icon.draw(in: NSRect(x: x, y: node.midY - icon.size.height / 2, width: icon.size.width, height: icon.size.height))
            x += icon.size.width + 8
        }
        ("App start" as NSString).draw(at: NSPoint(x: x, y: node.midY - 8),
                                       withAttributes: [.font: StudioTheme.font(12.5, .semibold), .foregroundColor: StudioTheme.textPrimary])
    }

    private func drawHead(at end: NSPoint, color: NSColor) {
        let head = NSBezierPath()
        head.move(to: end)
        head.line(to: NSPoint(x: end.x - 8, y: end.y - 4.5))
        head.line(to: NSPoint(x: end.x - 8, y: end.y + 4.5))
        head.close()
        color.withAlphaComponent(0.9).setFill()
        head.fill()
    }

    /// `via name` in a pill halfway along an arrow.
    private func drawVia(_ name: String, between start: NSPoint, and end: NSPoint, color: NSColor) {
        drawVia(name, at: NSPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2), color: color)
    }

    private func drawVia(_ name: String, at mid: NSPoint, color: NSColor) {
        drawPill("via " + name, at: mid, color: color)
    }

    private func drawPill(_ text: String, at mid: NSPoint, color: NSColor) {
        let attributes: [NSAttributedString.Key: Any] = [.font: StudioTheme.mono(9.5, .medium), .foregroundColor: color.withAlphaComponent(0.9)]
        let size = (text as NSString).size(withAttributes: attributes)
        let pill = NSRect(x: mid.x - size.width / 2 - 6, y: mid.y - size.height / 2 - 2, width: size.width + 12, height: size.height + 4)
        StudioTheme.canvas.withAlphaComponent(0.92).setFill()
        NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
        (text as NSString).draw(at: NSPoint(x: pill.minX + 6, y: pill.minY + 2), withAttributes: attributes)
    }

    private func drawArrow(_ transition: UserFlow.Transition, in dirtyRect: NSRect, labeled: Bool) {
        // A planned action's arrow leaves from its own row.
        guard let row = transition.link.flatMap({ layoutResult.steps[$0] }) ?? layoutResult.events[transition.event],
              let from = layoutResult.cards[transition.from], let to = layoutResult.cards[transition.to] else { return }
        let start = NSPoint(x: from.maxX, y: row.midY)
        let end = NSPoint(x: to.minX, y: to.minY + 26)
        let path = NSBezierPath()
        path.move(to: start)
        let skips = (flow.layers[transition.to] ?? 0) - (flow.layers[transition.from] ?? 0) > 1
        var label = NSPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        if transition.isBack || skips {
            // Out to the right, over the top and into the target from the left: a way back, or past a column.
            let top = transition.isBack ? min(from.minY, to.minY) - 24 : cardsTop - 12
            label = NSPoint(x: (start.x + end.x) / 2, y: top)
            path.curve(to: NSPoint(x: (start.x + end.x) / 2, y: top), controlPoint1: NSPoint(x: start.x + 90, y: start.y),
                       controlPoint2: NSPoint(x: start.x + 90, y: top))
            path.curve(to: end, controlPoint1: NSPoint(x: end.x - 90, y: top), controlPoint2: NSPoint(x: end.x - 90, y: end.y))
        } else {
            let bend = max(60, (end.x - start.x) * 0.5)
            path.curve(to: end, controlPoint1: NSPoint(x: start.x + bend, y: start.y), controlPoint2: NSPoint(x: end.x - bend, y: end.y))
        }
        guard path.bounds.insetBy(dx: -40, dy: -20).intersects(dirtyRect) else { return }
        let planned = transition.link != nil
        let color = transition.isDismiss ? Self.dismissColor : planned ? Self.plannedColor
            : (transition.isBack ? Self.backColor : (transition.isNavigation ? Self.navigationColor : Self.actionColor))
        let highlighted = selectedID == transition.event || selectedID == transition.from || selectedID == transition.to
            || (transition.link != nil && selectedID == transition.link)
        path.lineWidth = highlighted ? 2.4 : 1.6
        if transition.isDismiss {
            path.setLineDash([5, 4], count: 2, phase: 0)
        } else if planned {
            path.setLineDash([7, 4], count: 2, phase: 0)
        } else if transition.isBack {
            path.setLineDash([5, 4], count: 2, phase: 0)
        }
        color.withAlphaComponent(highlighted ? 0.95 : 0.6).setStroke()
        path.stroke()
        drawHead(at: end, color: color)
        // Through a function: name the last one, the one that builds the screen.
        if labeled, let last = transition.via.last, !transition.isBack { drawVia(last, at: label, color: color) }
        // A planned one names how it shows the screen.
        if let text = transition.label { drawPill(text, at: label, color: color) }
    }
}
