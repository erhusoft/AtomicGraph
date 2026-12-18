import AppKit

/// The Quick Add menu of the Flow view: a small floating card at the point of work with a search field over a list of
/// library items in groups. Typing filters the list with the library's search, ↑ ↓ move the highlight, ↩ or a click
/// adds the item, esc closes it. Its owner says what it offers (``provider``) and adds what is chosen (``onChoose``).
@MainActor
final class FlowQuickAddView: NSView, NSTextFieldDelegate {
    static let width: CGFloat = 272
    /// The tallest the list grows before it scrolls.
    static let maximumListHeight: CGFloat = 300

    /// The groups to show for a search; set by the owner.
    var provider: ((String) -> [FlowLibrarySection])?
    /// An item was chosen by ↩ or a click.
    var onChoose: ((FlowLibraryItem) -> Void)?
    /// It closed, by esc, by the field losing the keyboard or by ``close()``.
    var onClose: (() -> Void)?

    private(set) var query = ""
    private(set) var sections: [FlowLibrarySection] = []
    /// What shows, in order.
    private(set) var items: [FlowLibraryItem] = []
    private(set) var highlightedIndex: Int?

    private let field = NSTextField()
    private let icon = NSImageView()
    private let divider = NSView()
    private let scroll = StudioScrollView()
    private let list = FlowQuickAddList(frame: .zero)
    private let emptyLabel = StudioTheme.label("No matches", size: 12, color: StudioTheme.textTertiary)
    private let hint = StudioTheme.label("↑↓ move  ·  ↩ add  ·  esc close", size: 10.5, color: StudioTheme.textTertiary)

    private static let fieldHeight: CGFloat = 40
    private static let hintHeight: CGFloat = 24

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        StudioTheme.stylePanel(self, radius: 12, fill: StudioTheme.blend(StudioTheme.sidebar, with: StudioTheme.control, 0.5))
        identifier = NSUserInterfaceItemIdentifier("flow.quickAdd")
        setAccessibilityRole(.popover)
        setAccessibilityLabel("Quick Add")
        icon.image = NSImage(systemSymbolName: "plus.magnifyingglass", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
        icon.contentTintColor = UserFlowDocumentView.plannedColor
        field.font = StudioTheme.font(13)
        field.textColor = StudioTheme.textPrimary
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.delegate = self
        field.identifier = NSUserInterfaceItemIdentifier("flow.quickAdd.search")
        field.setAccessibilityLabel("Quick Add search")
        divider.wantsLayer = true
        divider.layer?.backgroundColor = StudioTheme.hairline.themed
        scroll.documentView = list
        scroll.hasHorizontalScroller = false
        list.onClick = { [weak self] index in self?.choose(at: index) }
        list.onHover = { [weak self] index in self?.setHighlight(index, scroll: false) }
        emptyLabel.isHidden = true
        for view in [icon, field, divider, scroll, emptyLabel, hint] as [NSView] { addSubview(view) }
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: Accessors

    var highlightedItem: FlowLibraryItem? { highlightedIndex.flatMap { items.indices.contains($0) ? items[$0] : nil } }
    /// The group titles shown, in order.
    var visibleHeadings: [String] { sections.map(\.group.title) }
    var isShowingNoMatches: Bool { !emptyLabel.isHidden }
    /// Whether the keyboard is in its search field.
    var isSearchFocused: Bool { field.currentEditor() != nil && window?.firstResponder === field.currentEditor() }

    /// What the search field says while it is empty: where an item goes.
    var placeholder: String {
        get { field.placeholderString ?? "" }
        set {
            field.placeholderAttributedString = NSAttributedString(string: newValue, attributes: [
                .font: StudioTheme.font(13), .foregroundColor: StudioTheme.textTertiary,
            ])
            field.placeholderString = newValue
        }
    }

    /// An item's row, in this view's coordinates, while it shows.
    func itemFrame(of id: String) -> NSRect? {
        guard let index = items.firstIndex(where: { $0.id == id }), let row = list.itemRect(index) else { return nil }
        return convert(row, from: list)
    }

    /// A click at a point of this view: on an item's row, it adds the item.
    func click(at point: NSPoint) {
        list.click(at: list.convert(point, from: self))
    }

    // MARK: Showing

    /// Shows it with an empty search, sized to what it offers, and gives the search the keyboard.
    func present() {
        isHidden = false
        setQuery("")
        window?.makeFirstResponder(field)
    }

    func close() {
        guard !isHidden else { return }
        isHidden = true
        onClose?()
    }

    func setQuery(_ query: String) {
        if field.stringValue != query {
            field.stringValue = query
            // Set from code: the caret goes after it, as if typed.
            field.currentEditor()?.selectedRange = NSRange(location: (query as NSString).length, length: 0)
        }
        self.query = query
        sections = provider?(query) ?? []
        items = sections.flatMap(\.items)
        list.setSections(sections, colors: items.map { FlowLibraryView.color(for: $0.tab) })
        emptyLabel.isHidden = !items.isEmpty
        layoutContent()
        setHighlight(items.isEmpty ? nil : 0, scroll: true)
    }

    /// The size it takes for what it lists: the field, the list up to ``maximumListHeight`` and the hint.
    var fittingHeight: CGFloat {
        Self.fieldHeight + 1 + 6 + (items.isEmpty ? 34 : min(list.contentHeight, Self.maximumListHeight)) + Self.hintHeight
    }

    private func layoutContent() {
        let width = Self.width
        let listHeight = items.isEmpty ? 34 : min(list.contentHeight, Self.maximumListHeight)
        // Its top stays where it was placed as a search shortens or lengthens the list.
        let old = frame
        setFrameSize(NSSize(width: width, height: fittingHeight))
        if let superview, !superview.isFlipped, frame.height != old.height {
            setFrameOrigin(NSPoint(x: old.minX, y: old.maxY - frame.height))
        }
        icon.frame = NSRect(x: 14, y: (Self.fieldHeight - 16) / 2, width: 16, height: 16)
        field.frame = NSRect(x: 38, y: (Self.fieldHeight - 18) / 2, width: width - 52, height: 18)
        divider.frame = NSRect(x: 0, y: Self.fieldHeight, width: width, height: 1)
        scroll.frame = NSRect(x: 0, y: Self.fieldHeight + 1 + 6, width: width, height: listHeight)
        list.frame = NSRect(x: 0, y: 0, width: width, height: max(list.contentHeight, listHeight))
        emptyLabel.sizeToFit()
        emptyLabel.setFrameOrigin(NSPoint(x: 16, y: Self.fieldHeight + 1 + 14))
        hint.sizeToFit()
        hint.setFrameOrigin(NSPoint(x: 14, y: bounds.height - Self.hintHeight + (Self.hintHeight - hint.frame.height) / 2 - 2))
    }

    // MARK: Keyboard

    /// Moves the highlight `offset` items, stopping at the first and the last.
    func moveHighlight(by offset: Int) {
        guard !items.isEmpty else { return }
        setHighlight(min(max((highlightedIndex ?? 0) + offset, 0), items.count - 1), scroll: true)
    }

    /// Adds the highlighted item, if there is one.
    func chooseHighlighted() {
        guard let index = highlightedIndex else { return }
        choose(at: index)
    }

    /// Handles a command of the search field; whether it was used.
    @discardableResult
    func handle(_ command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertTab(_:)): moveHighlight(by: 1)
        case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.insertBacktab(_:)): moveHighlight(by: -1)
        case #selector(NSResponder.insertNewline(_:)): chooseHighlighted()
        case #selector(NSResponder.cancelOperation(_:)): close()
        default: return false
        }
        return true
    }

    private func choose(at index: Int) {
        guard items.indices.contains(index) else { return }
        onChoose?(items[index])
    }

    private func setHighlight(_ index: Int?, scroll: Bool) {
        highlightedIndex = index
        list.highlighted = index
        if scroll, let index, let row = list.itemRect(index) { list.scrollToVisible(row.insetBy(dx: 0, dy: -6)) }
    }

    // MARK: Field

    func controlTextDidChange(_ notification: Notification) { setQuery(field.stringValue) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        handle(commandSelector)
    }

    /// The keyboard left the field, for the details or the sidebar: it closes.
    func controlTextDidEndEditing(_ notification: Notification) { close() }

    // MARK: Mouse

    /// A press on the card's padding stays with it, not the canvas under it.
    override func mouseDown(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
}

/// The list of the Quick Add menu and of the Flow details' menus: a small heading per group, then a row per item with
/// its symbol and title. It never takes the keyboard, so the search keeps it while the pointer picks a row.
@MainActor
final class FlowQuickAddList: NSView {
    static let headingHeight: CGFloat = 24
    static let rowHeight: CGFloat = 28

    /// One row of a group: an optional symbol, a title and its tint.
    struct Entry {
        let title: String
        let symbol: String?
        let color: NSColor
    }

    var onClick: ((Int) -> Void)?
    var onHover: ((Int) -> Void)?
    var highlighted: Int? {
        didSet { if highlighted != oldValue { needsDisplay = true } }
    }
    /// The item marked as the current value, with a checkmark.
    var checked: Int? {
        didSet { if checked != oldValue { needsDisplay = true } }
    }
    /// How wide its rows are.
    var width: CGFloat = FlowQuickAddView.width

    private enum Row {
        case heading(String)
        case item(Int)
    }

    private var rows: [(row: Row, frame: NSRect)] = []
    private var titles: [String] = []
    private var symbols: [String?] = []
    private var colors: [NSColor] = []
    private var itemRows: [NSRect] = []
    private(set) var contentHeight: CGFloat = 0

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func setSections(_ sections: [FlowLibrarySection], colors: [NSColor]) {
        var index = 0
        setGroups(sections.map { section in
            (section.group.title, section.items.map { item in
                defer { index += 1 }
                return Entry(title: item.title, symbol: item.symbol, color: colors.indices.contains(index) ? colors[index] : StudioTheme.accent)
            })
        })
    }

    /// Groups of rows; a group without a heading starts with a thin gap instead.
    func setGroups(_ groups: [(heading: String?, entries: [Entry])]) {
        rows = []
        titles = []
        symbols = []
        colors = []
        itemRows = []
        var y: CGFloat = 0
        for (index, group) in groups.enumerated() {
            if index > 0 { y += 4 }
            if let heading = group.heading {
                rows.append((.heading(heading), NSRect(x: 0, y: y, width: width, height: Self.headingHeight)))
                y += Self.headingHeight
            } else {
                y += 6
            }
            for entry in group.entries {
                let frame = NSRect(x: 6, y: y, width: width - 12, height: Self.rowHeight)
                rows.append((.item(titles.count), frame))
                itemRows.append(frame)
                titles.append(entry.title)
                symbols.append(entry.symbol)
                colors.append(entry.color)
                y += Self.rowHeight
            }
        }
        contentHeight = y + 4
        needsDisplay = true
    }

    func itemRect(_ index: Int) -> NSRect? { itemRows.indices.contains(index) ? itemRows[index] : nil }

    private func index(at point: NSPoint) -> Int? { itemRows.firstIndex { $0.contains(point) } }

    func click(at point: NSPoint) {
        guard let index = index(at: point) else { return }
        onClick?(index)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        if let index = index(at: convert(event.locationInWindow, from: nil)) { onHover?(index) }
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        click(at: convert(event.locationInWindow, from: nil))
    }

    override func draw(_ dirtyRect: NSRect) {
        let headingAttributes: [NSAttributedString.Key: Any] = [.font: StudioTheme.font(10, .semibold), .foregroundColor: StudioTheme.textTertiary,
                                                                .kern: 0.4]
        let titleAttributes: [NSAttributedString.Key: Any] = [.font: StudioTheme.font(12.5, .medium), .foregroundColor: StudioTheme.textPrimary]
        for (row, frame) in rows where frame.intersects(dirtyRect) {
            switch row {
            case .heading(let title):
                let text = NSAttributedString(string: title.uppercased(), attributes: headingAttributes)
                text.draw(at: NSPoint(x: 16, y: frame.maxY - text.size().height - 4))
            case .item(let index):
                let tint = colors.indices.contains(index) ? colors[index] : StudioTheme.accent
                if highlighted == index {
                    let shape = NSBezierPath(roundedRect: frame, xRadius: 7, yRadius: 7)
                    StudioTheme.blend(StudioTheme.controlSelected, with: tint, 0.18).setFill()
                    shape.fill()
                    shape.lineWidth = 1
                    tint.withAlphaComponent(0.45).setStroke()
                    shape.stroke()
                }
                var textX = frame.minX + 12
                if let symbol = symbols[index], let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))?.tinted(tint) {
                    let box = NSRect(x: frame.minX + 10, y: frame.midY - 8, width: 16, height: 16)
                    image.draw(in: NSRect(x: box.midX - image.size.width / 2, y: box.midY - image.size.height / 2,
                                          width: image.size.width, height: image.size.height))
                    textX = frame.minX + 34
                }
                var trailing = frame.maxX - 10
                if checked == index, let mark = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "Current")?
                    .withSymbolConfiguration(.init(pointSize: 10, weight: .bold))?.tinted(tint) {
                    mark.draw(in: NSRect(x: frame.maxX - 12 - mark.size.width, y: frame.midY - mark.size.height / 2,
                                         width: mark.size.width, height: mark.size.height))
                    trailing -= mark.size.width + 8
                }
                let text = NSAttributedString(string: titles[index], attributes: titleAttributes)
                let size = text.size()
                text.draw(with: NSRect(x: textX, y: frame.midY - size.height / 2, width: max(0, trailing - textX), height: size.height),
                          options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            }
        }
    }
}
