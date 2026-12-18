import AppKit

// The controls of the Flow details, drawn in the studio's dark style instead of the system's default look: a menu
// button that opens a searchable list styled like Quick Add, a rounded text field, a switch and a small button.

/// A menu item of a ``FlowMenuButton`` that carries its symbol name and tint, so they leave with it when it is removed.
final class FlowChoiceItem: NSMenuItem {
    var symbol: String?
    var tint: NSColor?
}

/// One choice of a ``FlowMenuButton``: the index of its menu item, its title, symbol and tint.
struct FlowChoice: Equatable {
    let menuIndex: Int
    let title: String
    let symbol: String?
    let color: NSColor
}

/// A group of choices, under an optional heading.
struct FlowChoiceSection: Equatable {
    let title: String?
    var items: [FlowChoice]
}

/// A pop-up or pull-down button of the Flow details. It keeps its items in its `NSMenu`, so it selects and sends its
/// action like any pop-up button, but it draws as a dark rounded control and a click opens a floating list like the
/// Quick Add menu: groups with headings, tinted symbols, the current value checked, and a search for long lists.
@MainActor
final class FlowMenuButton: NSPopUpButton {
    /// The symbol before the title of a pull-down, such as `plus` for an add menu.
    var leadingSymbol: String?
    /// The tint of the pull-down's leading symbol and of the outline while the list shows.
    var accent: NSColor = UserFlowDocumentView.plannedColor
    /// The narrowest its list is; the list is at least as wide as the button.
    var minimumListWidth: CGFloat = 236
    /// What a pop-up shows while no item is selected.
    var placeholder = "Choose…" {
        didSet { needsDisplay = true }
    }

    /// The label of a menu that is a row of a panel: at the left, with the value at the right and no box.
    var rowTitle: String? {
        didSet {
            setAccessibilityLabel(rowTitle)
            needsDisplay = true
        }
    }

    /// A row's hover pill goes past the row's edge, where its value ends.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets(top: 0, left: 0, bottom: 0, right: rowTitle == nil ? 0 : 6) }

    private var panel: FlowChoicePanel?
    private var monitor: Any?
    private var resignObserver: NSObjectProtocol?
    private(set) var choicesView: FlowChoiceMenuView?
    private(set) var isShowingChoices = false {
        didSet { needsDisplay = true }
    }
    fileprivate var isHovered = false {
        didSet { if isHovered != oldValue { needsDisplay = true } }
    }

    override class var cellClass: AnyClass? {
        get { FlowMenuButtonCell.self }
        set {}
    }

    override init(frame buttonFrame: NSRect, pullsDown flag: Bool) {
        super.init(frame: buttonFrame, pullsDown: flag)
        isBordered = false
        font = StudioTheme.font(12, .medium)
        focusRingType = .none
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 28).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 28) }

    // MARK: Items

    /// Adds a choice with its value (the item's represented object), symbol and tint.
    func addChoice(_ title: String, value: Any? = nil, symbol: String? = nil, tint: NSColor? = nil) {
        let item = FlowChoiceItem(title: title, action: nil, keyEquivalent: "")
        item.representedObject = value
        item.symbol = symbol
        item.tint = tint
        if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        menu?.addItem(item)
    }

    /// Starts a group with a heading.
    func addSection(_ title: String) {
        menu?.addItem(NSMenuItem.sectionHeader(title: title))
    }

    func symbol(of item: NSMenuItem?) -> String? { (item as? FlowChoiceItem)?.symbol }
    func tint(of item: NSMenuItem?) -> NSColor? { (item as? FlowChoiceItem)?.tint }

    /// The choices, in groups: a section heading or a separator starts a group; a pull-down's title item is left out.
    var choiceSections: [FlowChoiceSection] {
        var sections: [FlowChoiceSection] = []
        var current = FlowChoiceSection(title: nil, items: [])
        for (index, item) in itemArray.enumerated() {
            if pullsDown && index == 0 { continue }
            if item.isSectionHeader || item.isSeparatorItem {
                if !current.items.isEmpty { sections.append(current) }
                current = FlowChoiceSection(title: item.isSectionHeader ? item.title : nil, items: [])
                continue
            }
            current.items.append(FlowChoice(menuIndex: index, title: item.title, symbol: symbol(of: item),
                                            color: tint(of: item) ?? StudioTheme.accent))
        }
        if !current.items.isEmpty { sections.append(current) }
        return sections
    }

    /// The choice shown as the current value; a pull-down has none.
    var checkedChoice: FlowChoice? {
        guard !pullsDown, indexOfSelectedItem >= 0 else { return nil }
        return choiceSections.lazy.flatMap(\.items).first { $0.menuIndex == self.indexOfSelectedItem }
    }

    // MARK: The list

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isShowingChoices ? closeChoices() : showChoices()
    }

    override func performClick(_ sender: Any?) {
        guard isEnabled else { return }
        showChoices()
    }

    /// Opens the list under the button (above it when there is no room below), with the current value highlighted.
    func showChoices() {
        closeChoices()
        let view = FlowChoiceMenuView(sections: choiceSections, checked: checkedChoice, width: max(bounds.width, minimumListWidth),
                                      placeholder: pullsDown ? title : "Search")
        view.onChoose = { [weak self] choice in self?.choose(choice) }
        view.onCancel = { [weak self] in self?.closeChoices() }
        choicesView = view
        isShowingChoices = true
        guard let window else { return }
        let panel = FlowChoicePanel(contentRect: NSRect(origin: .zero, size: view.frame.size))
        panel.contentView = view
        let onScreen = window.convertToScreen(convert(bounds, to: nil))
        let visible = window.screen?.visibleFrame ?? .infinite
        var origin = NSPoint(x: onScreen.minX, y: onScreen.minY - 4 - view.frame.height)
        if origin.y < visible.minY { origin.y = onScreen.maxY + 4 }
        if origin.x + view.frame.width > visible.maxX { origin.x = visible.maxX - view.frame.width - 8 }
        panel.setFrameOrigin(origin)
        window.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
        view.focus()
        self.panel = panel
        // A click anywhere else, or the list losing the keyboard, closes it.
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            if let self, event.window !== self.panel { self.closeChoices() }
            return event
        }
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel,
                                                                queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.closeChoices() }
        }
    }

    func closeChoices() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        if let panel {
            self.panel = nil
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            window?.makeKey()
        }
        choicesView = nil
        if isShowingChoices { isShowingChoices = false }
    }

    /// Selects a choice and sends the action, as picking it from the menu would.
    func choose(_ choice: FlowChoice) {
        closeChoices()
        guard itemArray.indices.contains(choice.menuIndex) else { return }
        selectItem(at: choice.menuIndex)
        sendAction(action, to: target)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { closeChoices() }
        super.viewWillMove(toWindow: newWindow)
    }

    // MARK: Hover

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
}

/// Draws a ``FlowMenuButton``: a rounded dark field with the current value's symbol and title and a chevron.
final class FlowMenuButtonCell: NSPopUpButtonCell {
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        MainActor.assumeIsolated { drawButton(cellFrame, in: controlView) }
    }

    @MainActor
    private func drawButton(_ frame: NSRect, in controlView: NSView) {
        guard let button = controlView as? FlowMenuButton else { return super.draw(withFrame: frame, in: controlView) }
        let box = frame.insetBy(dx: 0.5, dy: 0.5)
        if let rowTitle = button.rowTitle { return drawRow(rowTitle, in: frame, of: button) }
        let shape = NSBezierPath(roundedRect: box, xRadius: 7, yRadius: 7)
        (button.isShowingChoices ? StudioTheme.controlSelected : StudioTheme.ink.withAlphaComponent(button.isHovered ? 0.1 : 0.06)).setFill()
        shape.fill()
        if button.isShowingChoices {
            shape.lineWidth = 1
            button.accent.withAlphaComponent(0.7).setStroke()
            shape.stroke()
        }

        let enabled = button.isEnabled
        let item = button.pullsDown ? nil : button.selectedItem
        let title = button.pullsDown ? (button.itemArray.first?.title ?? "") : (item?.title ?? button.placeholder)
        let isPlaceholder = !button.pullsDown && (item == nil || (item?.representedObject as? String) == "")
        var x = box.minX + 10
        let symbol = button.pullsDown ? button.leadingSymbol : button.symbol(of: item)
        let tint = button.pullsDown ? button.accent : (button.tint(of: item) ?? StudioTheme.textSecondary)
        if let symbol, let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))?.tinted(enabled ? tint : StudioTheme.textTertiary) {
            image.draw(in: NSRect(x: x + (14 - image.size.width) / 2, y: box.midY - image.size.height / 2,
                                  width: image.size.width, height: image.size.height))
            x += 22
        }
        let chevronName = button.pullsDown ? "chevron.down" : "chevron.up.chevron.down"
        var trailing = box.maxX - 10
        if let chevron = NSImage(systemSymbolName: chevronName, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .bold))?.tinted(StudioTheme.textTertiary) {
            chevron.draw(in: NSRect(x: trailing - chevron.size.width, y: box.midY - chevron.size.height / 2,
                                    width: chevron.size.width, height: chevron.size.height))
            trailing -= chevron.size.width + 8
        }
        let color = !enabled || isPlaceholder ? StudioTheme.textTertiary : StudioTheme.textPrimary
        let attributes: [NSAttributedString.Key: Any] = [.font: button.font ?? StudioTheme.font(12, .medium), .foregroundColor: color]
        let text = NSAttributedString(string: title, attributes: attributes)
        let size = text.size()
        text.draw(with: NSRect(x: x, y: box.midY - size.height / 2, width: max(0, trailing - x), height: size.height),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    /// A row: its label in gray, then the value and the arrows at the right, in a pill under the pointer.
    @MainActor
    private func drawRow(_ title: String, in frame: NSRect, of button: FlowMenuButton) {
        let item = button.selectedItem
        let isPlaceholder = item == nil || (item?.representedObject as? String) == ""
        let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
        let label = NSAttributedString(string: title, attributes: [.font: StudioTheme.font(12), .foregroundColor: StudioTheme.textSecondary])
        let value = NSAttributedString(string: item?.title ?? button.placeholder, attributes: [
            .font: StudioTheme.font(12, .medium),
            .foregroundColor: !button.isEnabled || isPlaceholder ? StudioTheme.textTertiary : StudioTheme.textPrimary,
        ])
        let labelSize = label.size(), valueSize = value.size()
        let labelWidth = min(ceil(labelSize.width), frame.width * 0.45)
        var trailing = frame.maxX - 6
        let chevron = NSImage(systemSymbolName: "chevron.up.chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 8.5, weight: .semibold))?.tinted(StudioTheme.textTertiary)
        if let chevron { trailing -= chevron.size.width + 5 }
        let width = min(ceil(valueSize.width) + 1, max(0, trailing - frame.minX - labelWidth - 14))
        if button.isHovered || button.isShowingChoices {
            let pill = NSRect(x: trailing - width - 8, y: frame.midY - 12, width: frame.maxX - trailing + width + 8, height: 24)
            StudioTheme.ink.withAlphaComponent(0.08).setFill()
            NSBezierPath(roundedRect: pill, xRadius: 6, yRadius: 6).fill()
        }
        label.draw(with: NSRect(x: frame.minX, y: frame.midY - labelSize.height / 2, width: labelWidth, height: labelSize.height), options: options)
        value.draw(with: NSRect(x: trailing - width, y: frame.midY - valueSize.height / 2, width: width, height: valueSize.height), options: options)
        chevron?.draw(in: NSRect(x: trailing + 5, y: frame.midY - (chevron?.size.height ?? 0) / 2,
                                 width: chevron?.size.width ?? 0, height: chevron?.size.height ?? 0))
    }
}

/// The floating window of a ``FlowMenuButton``'s list: borderless and transparent, so the list's card is its look.
@MainActor
final class FlowChoicePanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        level = .popUpMenu
        appearance = StudioTheme.appearance
    }

    override var canBecomeKey: Bool { true }
}

/// The list of a ``FlowMenuButton``, in the Quick Add menu's look: a search field over long lists, groups with
/// headings, the current value checked. ↑ ↓ move the highlight, ↩ or a click chooses, esc closes.
@MainActor
final class FlowChoiceMenuView: NSView, NSTextFieldDelegate {
    /// Lists longer than this can be searched.
    static let searchThreshold = 7
    static let maximumListHeight: CGFloat = 320

    var onChoose: ((FlowChoice) -> Void)?
    var onCancel: (() -> Void)?

    private let sections: [FlowChoiceSection]
    private let checked: FlowChoice?
    private let width: CGFloat
    private let field = NSTextField()
    private let icon = NSImageView()
    private let divider = NSView()
    private let scroll = StudioScrollView()
    private let list = FlowQuickAddList(frame: .zero)
    private let emptyLabel = StudioTheme.label("No matches", size: 12, color: StudioTheme.textTertiary)
    private(set) var visibleChoices: [FlowChoice] = []
    private(set) var highlightedIndex: Int?
    private(set) var query = ""

    private static let fieldHeight: CGFloat = 38

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    var hasSearchField: Bool { !field.isHidden }
    var highlightedChoice: FlowChoice? { highlightedIndex.flatMap { visibleChoices.indices.contains($0) ? visibleChoices[$0] : nil } }

    init(sections: [FlowChoiceSection], checked: FlowChoice?, width: CGFloat, placeholder: String) {
        self.sections = sections
        self.checked = checked
        self.width = width
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 100))
        StudioTheme.stylePanel(self, radius: 12, fill: StudioTheme.blend(StudioTheme.sidebar, with: StudioTheme.control, 0.5))
        identifier = NSUserInterfaceItemIdentifier("flow.choices")
        setAccessibilityRole(.menu)
        let searchable = sections.reduce(0) { $0 + $1.items.count } > Self.searchThreshold
        icon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
        icon.contentTintColor = UserFlowDocumentView.plannedColor
        field.font = StudioTheme.font(13)
        field.textColor = StudioTheme.textPrimary
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.delegate = self
        field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [
            .font: StudioTheme.font(13), .foregroundColor: StudioTheme.textTertiary,
        ])
        field.identifier = NSUserInterfaceItemIdentifier("flow.choices.search")
        field.isHidden = !searchable
        icon.isHidden = !searchable
        divider.isHidden = !searchable
        divider.wantsLayer = true
        divider.layer?.backgroundColor = StudioTheme.hairline.themed
        list.width = width
        scroll.documentView = list
        scroll.hasHorizontalScroller = false
        list.onClick = { [weak self] index in self?.choose(at: index) }
        list.onHover = { [weak self] index in self?.setHighlight(index, scroll: false) }
        emptyLabel.isHidden = true
        for view in [icon, field, divider, scroll, emptyLabel] as [NSView] { addSubview(view) }
        setQuery("")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Gives the keyboard to the search field, or to the list itself when it has none.
    func focus() {
        window?.makeFirstResponder(hasSearchField ? field : self)
    }

    /// Filters the choices by title, keeping their groups; the current value, else the first match, is highlighted.
    func setQuery(_ query: String) {
        self.query = query
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        let shown = sections.compactMap { section -> FlowChoiceSection? in
            let items = needle.isEmpty ? section.items : section.items.filter { $0.title.lowercased().contains(needle) }
            return items.isEmpty ? nil : FlowChoiceSection(title: section.title, items: items)
        }
        visibleChoices = shown.flatMap(\.items)
        list.setGroups(shown.map { section in
            (section.title, section.items.map { FlowQuickAddList.Entry(title: $0.title, symbol: $0.symbol, color: $0.color) })
        })
        list.checked = checked.flatMap { checked in visibleChoices.firstIndex { $0.menuIndex == checked.menuIndex } }
        emptyLabel.isHidden = !visibleChoices.isEmpty
        layoutContent()
        setHighlight(list.checked ?? (visibleChoices.isEmpty ? nil : 0), scroll: true)
    }

    private func layoutContent() {
        let top = hasSearchField ? Self.fieldHeight + 1 : 0
        let listHeight = visibleChoices.isEmpty ? 34 : min(list.contentHeight + 2, Self.maximumListHeight)
        setFrameSize(NSSize(width: width, height: top + listHeight + 6))
        window?.setContentSize(frame.size)
        icon.frame = NSRect(x: 14, y: (Self.fieldHeight - 16) / 2, width: 16, height: 16)
        field.frame = NSRect(x: 38, y: (Self.fieldHeight - 18) / 2, width: width - 52, height: 18)
        divider.frame = NSRect(x: 0, y: Self.fieldHeight, width: width, height: 1)
        scroll.frame = NSRect(x: 0, y: top + 2, width: width, height: listHeight)
        list.frame = NSRect(x: 0, y: 0, width: width, height: max(list.contentHeight, listHeight))
        emptyLabel.sizeToFit()
        emptyLabel.setFrameOrigin(NSPoint(x: 16, y: top + 10))
    }

    // MARK: Keyboard

    func moveHighlight(by offset: Int) {
        guard !visibleChoices.isEmpty else { return }
        setHighlight(min(max((highlightedIndex ?? 0) + offset, 0), visibleChoices.count - 1), scroll: true)
    }

    func chooseHighlighted() {
        guard let index = highlightedIndex else { return }
        choose(at: index)
    }

    /// Handles a key command; whether it was used.
    @discardableResult
    func handle(_ command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertTab(_:)): moveHighlight(by: 1)
        case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.insertBacktab(_:)): moveHighlight(by: -1)
        case #selector(NSResponder.insertNewline(_:)): chooseHighlighted()
        case #selector(NSResponder.cancelOperation(_:)): onCancel?()
        default: return false
        }
        return true
    }

    override func keyDown(with event: NSEvent) {
        interpretKeyEvents([event])
    }

    override func doCommand(by selector: Selector) {
        if !handle(selector) { super.doCommand(by: selector) }
    }

    override func cancelOperation(_ sender: Any?) { onCancel?() }

    func controlTextDidChange(_ notification: Notification) { setQuery(field.stringValue) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        handle(commandSelector)
    }

    private func choose(at index: Int) {
        guard visibleChoices.indices.contains(index) else { return }
        onChoose?(visibleChoices[index])
    }

    private func setHighlight(_ index: Int?, scroll: Bool) {
        highlightedIndex = index
        list.highlighted = index
        if scroll, let index, let row = list.itemRect(index) { list.scrollToVisible(row.insetBy(dx: 0, dy: -6)) }
    }
}

/// A text field of the Flow details: a dark rounded field with padding, outlined in the accent while it is edited.
@MainActor
final class FlowTextField: NSTextField {
    override class var cellClass: AnyClass? {
        get { FlowTextFieldCell.self }
        set {}
    }

    private static let fill = StudioTheme.blend(StudioTheme.window, with: StudioTheme.control, 0.55)

    /// The value of a row of a panel: at the right, with no box until it is edited.
    var isRowValue = false {
        didSet {
            alignment = isRowValue ? .right : .left
            setEditing(false)
        }
    }

    /// A field showing `value`; `monospaced` for expressions.
    init(value: String, monospaced: Bool = false) {
        super.init(frame: .zero)
        isEditable = true
        isSelectable = true
        isBordered = false
        isBezeled = false
        drawsBackground = false
        focusRingType = .none
        usesSingleLineMode = true
        cell?.isScrollable = true
        cell?.wraps = false
        font = monospaced ? .monospacedSystemFont(ofSize: 11.5, weight: .regular) : StudioTheme.font(12)
        textColor = StudioTheme.textPrimary
        stringValue = value
        wantsLayer = true
        layer?.backgroundColor = Self.fill.themed
        layer?.cornerRadius = 7
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 28).isActive = true
    }

    override init(frame frameRect: NSRect) { super.init(frame: frameRect) }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 28) }

    override var placeholderString: String? {
        didSet {
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = alignment
            paragraph.lineBreakMode = .byTruncatingTail
            placeholderAttributedString = placeholderString.map {
                NSAttributedString(string: $0, attributes: [.font: font ?? StudioTheme.font(12), .foregroundColor: StudioTheme.textTertiary,
                                                            .paragraphStyle: paragraph])
            }
        }
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { setEditing(true) }
        return became
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        setEditing(false)
    }

    private func setEditing(_ editing: Bool) {
        layer?.borderWidth = editing ? 1 : 0
        layer?.borderColor = StudioTheme.accent.withAlphaComponent(0.8).themed
        layer?.backgroundColor = editing || !isRowValue ? Self.fill.themed : nil
    }
}

/// Insets the text of a ``FlowTextField`` and centers it vertically, while drawn and while edited.
final class FlowTextFieldCell: NSTextFieldCell {
    private func textRect(_ rect: NSRect) -> NSRect {
        let height = ceil((font?.ascender ?? 10) - (font?.descender ?? -3) + (font?.leading ?? 0)) + 1
        let inset: CGFloat = alignment == .right ? 4 : 9
        return NSRect(x: rect.minX + inset, y: rect.midY - height / 2, width: max(0, rect.width - inset * 2), height: height)
    }

    override func drawingRect(forBounds rect: NSRect) -> NSRect { textRect(rect) }
    override func titleRect(forBounds rect: NSRect) -> NSRect { textRect(rect) }

    override func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: textRect(rect), in: controlView, editor: textObj, delegate: delegate, event: event)
    }

    override func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, start selStart: Int,
                         length selLength: Int) {
        super.select(withFrame: textRect(rect), in: controlView, editor: textObj, delegate: delegate, start: selStart, length: selLength)
    }
}

/// An on/off row: its title at the left and a small switch, green when on, at the right. It is a toggle button,
/// so its `state` flips on a click as a checkbox's does.
@MainActor
final class FlowToggleButton: NSButton {
    init(title: String, isOn: Bool, target: AnyObject?, action: Selector?) {
        super.init(frame: .zero)
        setButtonType(.toggle)
        isBordered = false
        imagePosition = .imageTrailing
        imageHugsTitle = false
        alignment = .left
        image = Self.switchImage(on: false)
        alternateImage = Self.switchImage(on: true)
        attributedTitle = NSAttributedString(string: title, attributes: [
            .font: StudioTheme.font(12), .foregroundColor: StudioTheme.textSecondary,
        ])
        attributedAlternateTitle = attributedTitle
        state = isOn ? .on : .off
        self.target = target
        self.action = action
        setAccessibilityRole(.checkBox)
        setAccessibilityLabel(title)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 26).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The pill drawn for a state.
    static func switchImage(on: Bool) -> NSImage {
        let size = NSSize(width: 28, height: 16)
        let image = NSImage(size: size, flipped: false) { rect in
            let track = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 7.5, yRadius: 7.5)
            (on ? StudioTheme.accentFill : StudioTheme.controlHover).setFill()
            track.fill()
            track.lineWidth = 1
            (on ? StudioTheme.accentFill : StudioTheme.border).setStroke()
            track.stroke()
            let knob = NSRect(x: on ? rect.maxX - 14 : rect.minX + 2, y: rect.minY + 2, width: 12, height: 12)
            (on ? NSColor.white : StudioTheme.textSecondary).setFill()
            NSBezierPath(ovalIn: knob).fill()
            return true
        }
        image.isTemplate = false
        image.cacheMode = .never
        return image
    }
}

/// A small button of the Flow details: a dark rounded control with a tinted symbol and an optional title.
@MainActor
final class FlowPanelButton: NSButton {
    init(title: String, symbol: String?, tint: NSColor = StudioTheme.textSecondary, target: AnyObject?, action: Selector?) {
        super.init(frame: .zero)
        isBordered = false
        bezelStyle = .regularSquare
        self.target = target
        self.action = action
        if let symbol {
            image = NSImage(systemSymbolName: symbol, accessibilityDescription: title.isEmpty ? nil : title)?
                .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
            imagePosition = title.isEmpty ? .imageOnly : .imageLeading
            imageHugsTitle = true
        }
        contentTintColor = tint
        attributedTitle = NSAttributedString(string: title.isEmpty ? "" : (symbol == nil ? title : " " + title), attributes: [
            .font: StudioTheme.font(11.5, .medium), .foregroundColor: StudioTheme.textPrimary,
        ])
        wantsLayer = true
        layer?.backgroundColor = StudioTheme.ink.withAlphaComponent(0.06).themed
        layer?.cornerRadius = 7
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 28).isActive = true
        if title.isEmpty { widthAnchor.constraint(equalToConstant: 30).isActive = true }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize {
        let size = super.intrinsicContentSize
        return NSSize(width: size.width + 20, height: 28)
    }

    override var isEnabled: Bool {
        didSet { alphaValue = isEnabled ? 1 : 0.45 }
    }
}

/// A segmented picker in the style of iOS, dressed as the panel's buttons: a dark rounded track with their border, a
/// raised thumb that slides under the selected segment, and thin dividers between the segments it is not next to. The
/// segments are borderless buttons, arranged equally.
final class FlowSegmentedBar: NSStackView {
    static let trackColor = StudioTheme.control
    static let thumbColor = StudioTheme.controlSelected

    private let thumb = NSView()
    private var dividers: [NSView] = []
    private(set) var selectedIndex = 0

    init() {
        super.init(frame: .zero)
        orientation = .horizontal
        distribution = .fillEqually
        spacing = 0
        edgeInsets = NSEdgeInsets(top: 2, left: 2, bottom: 2, right: 2)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.backgroundColor = Self.trackColor.themed
        thumb.wantsLayer = true
        thumb.layer?.cornerRadius = 6
        thumb.layer?.backgroundColor = Self.thumbColor.themed
        thumb.layer?.borderWidth = 1
        thumb.layer?.borderColor = StudioTheme.border.themed
        thumb.layer?.shadowColor = NSColor.black.cgColor
        thumb.layer?.shadowOpacity = 0.12
        thumb.layer?.shadowRadius = 3
        thumb.layer?.shadowOffset = CGSize(width: 0, height: -1)
        thumb.layer?.masksToBounds = false
        addSubview(thumb, positioned: .below, relativeTo: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var segmentCount: Int { arrangedSubviews.count }

    /// Where the thumb is, in the bar's coordinates.
    var thumbFrame: NSRect { thumb.frame }

    /// The dividers that show, by the index of the segment on their left.
    var visibleDividers: [Int] { dividers.indices.filter { !dividers[$0].isHidden } }

    /// Adds a segment: a borderless button titled `title` that sends `action` to `target`.
    @discardableResult
    func addSegment(_ title: String, identifier: String, target: AnyObject?, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: target, action: action)
        button.isBordered = false
        button.setButtonType(.momentaryChange)
        button.identifier = NSUserInterfaceItemIdentifier(identifier)
        button.setAccessibilityRole(.radioButton)
        if !arrangedSubviews.isEmpty {
            let divider = NSView()
            divider.wantsLayer = true
            divider.layer?.backgroundColor = StudioTheme.border.themed
            addSubview(divider, positioned: .above, relativeTo: thumb)
            dividers.append(divider)
        }
        addArrangedSubview(button)
        updateTitles()
        return button
    }

    /// Selects a segment; the thumb slides to it when `animated`.
    func select(_ index: Int, animated: Bool) {
        guard arrangedSubviews.indices.contains(index) else { return }
        selectedIndex = index
        updateTitles()
        layoutSubtreeIfNeeded()
        placeThumb(animated: animated)
    }

    override func layout() {
        super.layout()
        placeThumb(animated: false)
    }

    private func placeThumb(animated: Bool) {
        let segments = arrangedSubviews
        guard segments.indices.contains(selectedIndex) else { return }
        let target = segments[selectedIndex].frame
        let frame = NSRect(x: target.minX, y: bounds.minY + edgeInsets.bottom, width: target.width,
                           height: max(0, bounds.height - edgeInsets.top - edgeInsets.bottom))
        if animated && thumb.frame.width > 0 {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.22
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                context.allowsImplicitAnimation = true
                thumb.animator().frame = frame
            }
        } else {
            thumb.frame = frame
        }
        for (index, divider) in dividers.enumerated() where segments.indices.contains(index + 1) {
            let x = segments[index + 1].frame.minX
            divider.frame = NSRect(x: x - 0.5, y: bounds.midY - 7, width: 1, height: 14)
            divider.isHidden = index == selectedIndex || index + 1 == selectedIndex
        }
    }

    private func updateTitles() {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingTail
        for (index, view) in arrangedSubviews.enumerated() {
            guard let button = view as? NSButton else { continue }
            let selected = index == selectedIndex
            button.attributedTitle = NSAttributedString(string: button.title, attributes: [
                .font: StudioTheme.font(12, selected ? .semibold : .medium),
                .foregroundColor: selected ? StudioTheme.textPrimary : StudioTheme.textSecondary,
                .paragraphStyle: paragraph,
            ])
            button.setAccessibilityValue(selected)
        }
    }
}
