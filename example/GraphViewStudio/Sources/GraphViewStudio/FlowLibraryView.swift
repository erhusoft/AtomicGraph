import AppKit

/// The left sidebar of the Flow view: tabs, a search field and collapsible groups of chips, each a screen template, a
/// trigger or an action that a click adds to the design.
@MainActor
final class FlowLibraryView: NSView, NSSearchFieldDelegate {
    /// A chip was clicked.
    var onItemChosen: ((FlowLibraryItem) -> Void)?
    var onPrefabRenamed: ((String) -> Void)?
    var onPrefabDeleted: ((String) -> Void)?
    var prefabs: [FlowPrefab] = [] {
        didSet { reload() }
    }
    let instructionText = "Click to add, drag onto the flow, or press A"
    private(set) var tab = FlowLibraryTab.all
    private(set) var query = ""
    /// Groups closed by hand; every group starts open.
    private(set) var collapsedGroups = Set<String>()
    /// What shows now, in order.
    private(set) var sections: [FlowLibrarySection] = []
    /// The screen a trigger goes on, by name; `nil` while none is selected.
    var targetScreenName: String? {
        didSet { if targetScreenName != oldValue { updateHint() } }
    }
    /// The event an action goes on, by title; `nil` while no event is selected, when an action makes a new button.
    var targetEventName: String? {
        didSet { if targetEventName != oldValue { updateHint() } }
    }

    private let searchField = NSSearchField()
    private let hintLabel = NSTextField(wrappingLabelWithString: "")
    private let content = NSStackView()
    private let emptyLabel = StudioTheme.label("No matches", size: 12, color: StudioTheme.textTertiary)
    private var tabButtons: [FlowLibraryTab: StudioTitlebarButton] = [:]
    private var chips: [String: FlowLibraryChip] = [:]
    private var headers: [String: NSButton] = [:]

    /// The accent of a tab's chips: the colors the flow draws its arrows with.
    static func color(for tab: FlowLibraryTab) -> NSColor {
        switch tab {
        case .all, .screens: StudioTheme.accent
        case .triggers: UserFlowDocumentView.actionColor
        case .actions: UserFlowDocumentView.navigationColor
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        StudioTheme.styleCard(self)
        build()
        reload()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: State

    func setTab(_ tab: FlowLibraryTab) {
        guard tab != self.tab else { return }
        self.tab = tab
        updateTabs()
        reload()
    }

    func setQuery(_ query: String) {
        if searchField.stringValue != query { searchField.stringValue = query }
        guard query != self.query else { return }
        self.query = query
        reload()
    }

    /// Opens or closes a group.
    func toggleGroup(_ id: String) {
        if !collapsedGroups.insert(id).inserted { collapsedGroups.remove(id) }
        reload()
    }

    /// Puts the keyboard in the search field.
    func focusSearch() {
        window?.makeFirstResponder(searchField)
    }

    // MARK: Accessors

    var visibleGroupTitles: [String] { sections.map(\.group.title) }
    var visibleItemTitles: [String] { sections.flatMap(\.items).map(\.title) }
    var targetHint: String { hintLabel.stringValue }
    var searchPlaceholder: String? { searchField.placeholderString }
    /// The chip of an item, while it shows.
    func chip(for id: String) -> NSButton? { chips[id] }
    func tabButton(_ tab: FlowLibraryTab) -> NSButton? { tabButtons[tab] }
    /// The header of a group, while it shows.
    func groupHeader(_ id: String) -> NSButton? { headers[id] }

    // MARK: Building

    private func build() {
        let title = StudioTheme.label("Library", size: 12, weight: .semibold)
        let caption = NSTextField(wrappingLabelWithString: instructionText)
        caption.font = StudioTheme.font(11)
        caption.textColor = StudioTheme.textTertiary

        let tabs = NSStackView()
        tabs.orientation = .horizontal
        tabs.distribution = .fillEqually
        tabs.spacing = 2
        tabs.edgeInsets = NSEdgeInsets(top: 2, left: 2, bottom: 2, right: 2)
        StudioTheme.styleControl(tabs, radius: 8)
        for tab in FlowLibraryTab.allCases {
            let button = StudioTitlebarButton(frame: .zero)
            button.imagePosition = .noImage
            button.layer?.cornerRadius = 6
            button.selectedBackgroundColor = StudioTheme.controlSelected
            button.selectedBorderColor = StudioTheme.border
            button.identifier = NSUserInterfaceItemIdentifier("library.tab.\(tab.title)")
            button.tag = tab.rawValue
            button.target = self
            button.action = #selector(tabClicked(_:))
            button.toolTip = tab == .all ? "Every group" : "Only the \(tab.title.lowercased())"
            tabButtons[tab] = button
            tabs.addArrangedSubview(button)
        }
        updateTabs()

        searchField.placeholderString = "Search button, sheet, list…"
        searchField.delegate = self
        searchField.font = .systemFont(ofSize: 13)
        searchField.isBezeled = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        searchField.identifier = NSUserInterfaceItemIdentifier("library.search")
        let searchContainer = NSView()
        StudioTheme.styleControl(searchContainer, radius: 8)
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchContainer.addSubview(searchField)

        hintLabel.font = StudioTheme.font(11)
        hintLabel.textColor = StudioTheme.textSecondary
        updateHint()

        let top = NSStackView(views: [title, caption, tabs, searchContainer, hintLabel])
        top.orientation = .vertical
        top.alignment = .leading
        top.spacing = 10
        top.setCustomSpacing(3, after: title)
        top.setCustomSpacing(14, after: caption)
        top.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 12, right: 16)

        let divider = NSView()
        divider.wantsLayer = true
        divider.layer?.backgroundColor = StudioTheme.divider.themed

        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 4
        content.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 16, right: 16)
        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(content)
        let scroll = StudioScrollView()
        scroll.documentView = document
        emptyLabel.isHidden = true

        for view in [top, divider, scroll, emptyLabel] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        for view in [caption, tabs, searchContainer, hintLabel] as [NSView] {
            view.widthAnchor.constraint(equalTo: top.widthAnchor, constant: -32).isActive = true
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: topAnchor),
            top.leadingAnchor.constraint(equalTo: leadingAnchor),
            top.trailingAnchor.constraint(equalTo: trailingAnchor),
            tabs.heightAnchor.constraint(equalToConstant: 28),
            searchContainer.heightAnchor.constraint(equalToConstant: 30),
            searchField.leadingAnchor.constraint(equalTo: searchContainer.leadingAnchor, constant: 6),
            searchField.trailingAnchor.constraint(equalTo: searchContainer.trailingAnchor, constant: -6),
            searchField.centerYAnchor.constraint(equalTo: searchContainer.centerYAnchor),
            divider.topAnchor.constraint(equalTo: top.bottomAnchor),
            divider.leadingAnchor.constraint(equalTo: leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: trailingAnchor),
            divider.heightAnchor.constraint(equalToConstant: 1),
            scroll.topAnchor.constraint(equalTo: divider.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            content.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            content.topAnchor.constraint(equalTo: document.topAnchor),
            content.bottomAnchor.constraint(equalTo: document.bottomAnchor),
            emptyLabel.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: 18),
            emptyLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
        ])
    }

    private func updateTabs() {
        for (tab, button) in tabButtons {
            button.isSelected = tab == self.tab
            button.attributedTitle = NSAttributedString(string: tab.title, attributes: [
                .font: StudioTheme.font(11.5, button.isSelected ? .semibold : .medium),
                .foregroundColor: button.isSelected ? StudioTheme.textPrimary : StudioTheme.textSecondary,
                .paragraphStyle: {
                    let paragraph = NSMutableParagraphStyle()
                    paragraph.alignment = .center
                    return paragraph
                }(),
            ])
        }
    }

    private func updateHint() {
        switch (targetScreenName, targetEventName) {
        case let (screen?, event?): hintLabel.stringValue = "Triggers go on \(screen); actions on \(event)."
        case let (screen?, nil): hintLabel.stringValue = "Triggers go on \(screen); actions on a new button there."
        default: hintLabel.stringValue = "Select a screen or an event to add triggers and actions, or drag them onto one."
        }
    }

    /// Shows the groups of the tab with the items the search finds.
    private func reload() {
        sections = FlowLibrary.sections(tab: tab, query: query, collapsed: collapsedGroups, prefabs: prefabs)
        for view in content.arrangedSubviews {
            content.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        chips = [:]
        headers = [:]
        var lastTab: FlowLibraryTab?
        for section in sections {
            let group = section.group
            if tab == .all, group.tab != lastTab {
                // In All, a heading for each tab's groups.
                let heading = StudioTheme.sectionLabel(group.tab.title)
                if lastTab != nil { content.setCustomSpacing(14, after: content.arrangedSubviews.last ?? heading) }
                add(heading)
                lastTab = group.tab
            }
            let header = groupHeaderButton(section)
            headers[group.id] = header
            add(header)
            guard !section.isCollapsed else { continue }
            let flow = TagFlowView()
            flow.spacing = 6
            flow.lineSpacing = 6
            let height = flow.heightAnchor.constraint(equalToConstant: 0)
            height.isActive = true
            flow.onHeightChange = { height.constant = $0 }
            flow.setTags(section.items.map { item in
                let chip = FlowLibraryChip(item: item, color: Self.color(for: item.tab))
                chip.target = self
                chip.action = #selector(chipClicked(_:))
                if let prefab = item.prefab {
                    chip.contextMenuProvider = { [weak self] in self?.prefabMenu(for: prefab.id) }
                }
                chips[item.id] = chip
                return chip
            })
            add(flow)
            content.setCustomSpacing(10, after: flow)
        }
        emptyLabel.isHidden = !sections.isEmpty
    }

    /// Adds a row to the groups, as wide as they are.
    private func add(_ view: NSView) {
        content.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -(content.edgeInsets.left + content.edgeInsets.right)).isActive = true
    }

    private func groupHeaderButton(_ section: FlowLibrarySection) -> NSButton {
        let button = StudioTitlebarButton(frame: .zero)
        button.identifier = NSUserInterfaceItemIdentifier("library.group.\(section.group.id)")
        button.image = NSImage(systemSymbolName: section.isCollapsed ? "chevron.right" : "chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .bold))
        button.imagePosition = .imageLeading
        button.imageHugsTitle = true
        button.alignment = .left
        button.contentTintColor = StudioTheme.textTertiary
        button.layer?.cornerRadius = 6
        let title = NSMutableAttributedString(string: " " + section.group.title, attributes: [
            .font: StudioTheme.font(12, .semibold), .foregroundColor: StudioTheme.textPrimary,
        ])
        title.append(NSAttributedString(string: "  \(section.count)", attributes: [
            .font: StudioTheme.mono(10.5), .foregroundColor: StudioTheme.textTertiary,
        ]))
        button.attributedTitle = title
        button.toolTip = section.isCollapsed ? "Show \(section.group.title)" : "Hide \(section.group.title)"
        button.target = self
        button.action = #selector(groupClicked(_:))
        button.heightAnchor.constraint(equalToConstant: 26).isActive = true
        return button
    }

    // MARK: Actions

    /// Management belongs to user chips only; dialogs are supplied by the flow's owner.
    func prefabMenu(for id: String) -> NSMenu? {
        guard prefabs.contains(where: { $0.id == id }) else { return nil }
        let menu = NSMenu(title: "Prefab")
        menu.autoenablesItems = false
        for (title, action) in [("Rename…", #selector(renamePrefab(_:))), ("Delete", #selector(deletePrefab(_:)))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.representedObject = id
            item.target = self
            menu.addItem(item)
        }
        return menu
    }

    @objc private func renamePrefab(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        onPrefabRenamed?(id)
    }

    @objc private func deletePrefab(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        onPrefabDeleted?(id)
    }

    @objc private func tabClicked(_ sender: NSButton) {
        guard let tab = FlowLibraryTab(rawValue: sender.tag) else { return }
        setTab(tab)
    }

    @objc private func groupClicked(_ sender: NSButton) {
        guard let id = headers.first(where: { $0.value === sender })?.key else { return }
        toggleGroup(id)
    }

    @objc private func chipClicked(_ sender: FlowLibraryChip) {
        onItemChosen?(sender.item)
    }

    func controlTextDidChange(_ notification: Notification) { setQuery(searchField.stringValue) }
}

extension FlowLibrary {
    static var pasteboardTypeName: NSPasteboard.PasteboardType { NSPasteboard.PasteboardType(pasteboardType) }

    /// The item a chip put on `pasteboard`, if one did.
    static func item(from pasteboard: NSPasteboard) -> FlowLibraryItem? {
        pasteboard.string(forType: pasteboardTypeName).flatMap(item(id:))
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// An item of the library as a chip: its symbol in its tab's color and its title. A click sends its action, and so
/// does a double click, once; a drag carries its item to the flow.
@MainActor
final class FlowLibraryChip: NSButton, NSDraggingSource {
    static let height: CGFloat = 28
    let item: FlowLibraryItem
    let tint: NSColor
    var contextMenuProvider: (() -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? { contextMenuProvider?() }
    private var isHovered = false {
        didSet { needsDisplay = true }
    }

    init(item: FlowLibraryItem, color: NSColor) {
        self.item = item
        tint = color
        super.init(frame: .zero)
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        identifier = NSUserInterfaceItemIdentifier("library.item.\(item.id)")
        toolTip = item.summary
        setAccessibilityLabel(item.title)
        setAccessibilityHelp(item.summary)
        frame.size = intrinsicContentSize
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var titleAttributes: [NSAttributedString.Key: Any] {
        [.font: StudioTheme.font(12, .medium), .foregroundColor: StudioTheme.textPrimary]
    }

    private var symbol: NSImage? {
        NSImage(systemSymbolName: item.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))?.tinted(tint)
    }

    override var intrinsicContentSize: NSSize {
        let text = (item.title as NSString).size(withAttributes: titleAttributes).width
        return NSSize(width: ceil(10 + 16 + 6 + text + 12), height: Self.height)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    // MARK: Click or drag

    /// Where a press started, while it is still a click.
    private var pressStart: NSPoint?

    /// What a drag puts on the pasteboard: the item's id.
    func pasteboardItem() -> NSPasteboardItem {
        let pasteboardItem = NSPasteboardItem()
        pasteboardItem.setString(item.id, forType: FlowLibrary.pasteboardTypeName)
        return pasteboardItem
    }

    override func mouseDown(with event: NSEvent) {
        pressStart = convert(event.locationInWindow, from: nil)
        isHighlighted = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = pressStart else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard hypot(point.x - start.x, point.y - start.y) >= 4 else { return }
        pressStart = nil
        isHighlighted = false
        let dragged = NSDraggingItem(pasteboardWriter: pasteboardItem())
        dragged.setDraggingFrame(bounds, contents: snapshot())
        beginDraggingSession(with: [dragged], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            pressStart = nil
            isHighlighted = false
        }
        guard pressStart != nil, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        // A double click adds once: its first click already did.
        guard event.clickCount < 2 else { return }
        sendAction(action, to: target)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .copy : []
    }

    /// The chip as it looks, for the drag image.
    private func snapshot() -> NSImage {
        let image = NSImage(size: bounds.size)
        if let rep = bitmapImageRepForCachingDisplay(in: bounds) {
            cacheDisplay(in: bounds, to: rep)
            image.addRepresentation(rep)
        }
        return image
    }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        (isHighlighted ? StudioTheme.blend(StudioTheme.controlSelected, with: tint, 0.16)
            : (isHovered ? StudioTheme.blend(StudioTheme.controlHover, with: tint, 0.08) : StudioTheme.control)).setFill()
        shape.fill()
        shape.lineWidth = 1
        (isHovered ? tint.withAlphaComponent(0.6) : StudioTheme.border).setStroke()
        shape.stroke()
        if let icon = symbol {
            let box = NSRect(x: 10, y: bounds.midY - 8, width: 16, height: 16)
            let fitted = NSRect(x: box.midX - icon.size.width / 2, y: box.midY - icon.size.height / 2,
                                width: icon.size.width, height: icon.size.height)
            icon.draw(in: fitted)
        }
        let text = NSAttributedString(string: item.title, attributes: titleAttributes)
        let size = text.size()
        text.draw(at: NSPoint(x: 32, y: bounds.midY - size.height / 2))
    }
}
