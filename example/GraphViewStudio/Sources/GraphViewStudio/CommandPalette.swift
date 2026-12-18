import AppKit

/// Something the command palette can run: switch views, toggle filters, open panels or projects.
struct CommandPaletteAction {
    let id: String
    let title: String
    let subtitle: String
    let symbol: String
    let keywords: [String]
    let perform: () -> Void

    init(id: String, title: String, subtitle: String, symbol: String, keywords: [String] = [], perform: @escaping () -> Void) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.keywords = keywords
        self.perform = perform
    }
}

/// One row of the palette: a graph node or an action.
struct CommandPaletteItem {
    enum Kind: Equatable {
        case node(String)
        case action(String)
    }

    let kind: Kind
    let title: String
    let subtitle: String
    let symbol: String
    let color: NSColor?
    let perform: () -> Void

    var id: String {
        switch kind {
        case let .node(id): "node:\(id)"
        case let .action(id): "action:\(id)"
        }
    }
}

/// Ranks nodes (with the graph's field syntax, see ``ForceGraphQuery``) and actions for a palette query.
enum CommandPaletteSearch {
    static func results(query: String, nodes: [CallMapNode], actions: [CommandPaletteAction], limit: Int = 60,
                        color: (CallMapNode) -> NSColor? = { _ in nil },
                        selectNode: @escaping (String) -> Void = { _ in }) -> [CommandPaletteItem] {
        let terms = query.split(whereSeparator: \.isWhitespace).filter { $0 != "AND" }
        let plain = terms.filter { !$0.contains(":") }.joined(separator: " ").lowercased()

        func actionItem(_ action: CommandPaletteAction) -> CommandPaletteItem {
            CommandPaletteItem(kind: .action(action.id), title: action.title, subtitle: action.subtitle, symbol: action.symbol,
                               color: nil, perform: action.perform)
        }
        func nodeItem(_ node: CallMapNode) -> CommandPaletteItem {
            CommandPaletteItem(kind: .node(node.id), title: node.title, subtitle: "\(node.subtitle) · \(node.moduleName)",
                               symbol: node.sfSymbolName, color: color(node), perform: { selectNode(node.id) })
        }

        if terms.isEmpty {
            let sortedNodes = nodes.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            return actions.map(actionItem) + sortedNodes.prefix(max(0, limit - actions.count)).map(nodeItem)
        }

        var scored: [(score: Int, isAction: Bool, length: Int, order: Int, item: CommandPaletteItem)] = []
        // Actions understand plain words only; a field term such as `kind:function` is about nodes.
        if terms.allSatisfy({ !$0.contains(":") }) {
            for (order, action) in actions.enumerated() {
                let haystack = ([action.title, action.subtitle] + action.keywords).joined(separator: " ").lowercased()
                guard terms.allSatisfy({ haystack.contains($0.lowercased()) }) else { continue }
                scored.append((score(title: action.title, plain: plain), true, action.title.count, order, actionItem(action)))
            }
        }
        for (order, node) in nodes.enumerated() where ForceGraphQuery.matches(node, terms: terms) {
            scored.append((score(title: node.title, plain: plain), false, node.title.count, order, nodeItem(node)))
        }
        scored.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score < rhs.score }
            if lhs.isAction != rhs.isAction { return lhs.isAction }
            if lhs.length != rhs.length { return lhs.length < rhs.length }
            return lhs.order < rhs.order
        }
        return scored.prefix(limit).map(\.item)
    }

    /// Lower is better: exact title, title prefix, a word of the title starting with the text, anything else.
    private static func score(title: String, plain: String) -> Int {
        guard !plain.isEmpty else { return 3 }
        let lowered = title.lowercased()
        if lowered == plain { return 0 }
        if lowered.hasPrefix(plain) { return 1 }
        let words = lowered.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        if let first = plain.split(separator: " ").first, words.contains(where: { $0.hasPrefix(first) }) { return 2 }
        return 3
    }
}

/// The ⌘K palette: a floating, centered search box over the canvas that finds nodes and actions and is fully
/// driven by the keyboard (↑ ↓ to move, ↩ to run, esc to close).
@MainActor
final class CommandPaletteView: NSView, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    /// Produces the items for a query; set by the owner.
    var provider: ((String) -> [CommandPaletteItem])?
    var onClose: (() -> Void)?
    private(set) var items: [CommandPaletteItem] = []
    private(set) var selectedIndex = 0

    private let card = NSVisualEffectView()
    private let field = NSTextField()
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private let hint = NSTextField(labelWithString: "↑↓ to move  ·  ↩ to open  ·  esc to close")
    private var cardHeight: NSLayoutConstraint?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.28).themed
        card.material = .popover
        card.blendingMode = .withinWindow
        card.state = .active
        card.wantsLayer = true
        card.layer?.cornerRadius = 14
        card.layer?.masksToBounds = true
        card.layer?.borderWidth = 1
        card.layer?.borderColor = StudioTheme.border.themed
        StudioTheme.fill(card, with: StudioTheme.panel)
        card.translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)

        let icon = NSImageView(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .medium)) ?? NSImage())
        icon.contentTintColor = StudioTheme.textSecondary
        field.placeholderString = "Search nodes and actions…   module:  kind:  path:  name:"
        field.font = StudioTheme.font(17)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.textColor = StudioTheme.textPrimary
        field.delegate = self
        field.setAccessibilityLabel("Command palette search")
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("item"))
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 38
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .regular
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked)
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        hint.font = StudioTheme.font(11)
        hint.textColor = StudioTheme.textTertiary
        let divider = NSView()
        divider.wantsLayer = true
        divider.layer?.backgroundColor = StudioTheme.hairline.themed
        for view in [icon, field, divider, scroll, hint] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(view)
        }
        let height = card.heightAnchor.constraint(equalToConstant: 420)
        cardHeight = height
        let top = card.topAnchor.constraint(equalTo: topAnchor, constant: 90)
        top.priority = .defaultHigh
        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: centerXAnchor),
            top,
            card.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 12),
            card.widthAnchor.constraint(equalToConstant: 640).withPriority(.defaultHigh),
            card.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -24),
            card.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -12),
            height,
            icon.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            icon.centerYAnchor.constraint(equalTo: field.centerYAnchor),
            field.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
            field.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            field.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
            divider.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 14),
            divider.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            divider.heightAnchor.constraint(equalToConstant: 1),
            scroll.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 6),
            scroll.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -6),
            scroll.bottomAnchor.constraint(equalTo: hint.topAnchor, constant: -6),
            hint.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            hint.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Shows the palette with an empty query and gives it the keyboard.
    func present() {
        isHidden = false
        setQuery("")
        window?.makeFirstResponder(field)
    }

    func setQuery(_ query: String) {
        if field.stringValue != query { field.stringValue = query }
        items = provider?(query) ?? []
        selectedIndex = items.isEmpty ? -1 : 0
        table.reloadData()
        syncSelection()
        cardHeight?.constant = min(420, 96 + CGFloat(max(1, min(items.count, 9))) * table.rowHeight)
    }

    /// Handles the palette's keyboard commands; returns whether the command was used.
    @discardableResult
    func handle(_ command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertTab(_:)):
            move(by: 1)
        case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.insertBacktab(_:)):
            move(by: -1)
        case #selector(NSResponder.insertNewline(_:)):
            runSelected()
        case #selector(NSResponder.cancelOperation(_:)):
            close()
        default:
            return false
        }
        return true
    }

    private func move(by delta: Int) {
        guard !items.isEmpty else { return }
        selectedIndex = (max(0, selectedIndex) + delta + items.count) % items.count
        syncSelection()
    }

    private func syncSelection() {
        if items.indices.contains(selectedIndex) {
            table.selectRowIndexes(IndexSet(integer: selectedIndex), byExtendingSelection: false)
            table.scrollRowToVisible(selectedIndex)
        } else {
            table.deselectAll(nil)
        }
    }

    private func runSelected() {
        guard items.indices.contains(selectedIndex) else { return }
        let item = items[selectedIndex]
        close()
        item.perform()
    }

    func close() {
        guard !isHidden else { return }
        isHidden = true
        onClose?()
    }

    @objc private func rowClicked() {
        guard items.indices.contains(table.clickedRow) else { return }
        selectedIndex = table.clickedRow
        runSelected()
    }

    override func mouseDown(with event: NSEvent) {
        // A click on the dimmed backdrop, outside the card, closes the palette.
        if !card.frame.contains(convert(event.locationInWindow, from: nil)) { close() }
    }

    // MARK: Field

    func controlTextDidChange(_ notification: Notification) { setQuery(field.stringValue) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        handle(commandSelector)
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if table.selectedRow >= 0 { selectedIndex = table.selectedRow }
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { CommandPaletteRowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard items.indices.contains(row) else { return nil }
        let item = items[row]
        let cell = NSTableCellView()
        let icon = NSImageView(image: NSImage(systemSymbolName: item.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
            ?? NSImage(systemSymbolName: "circle", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = item.color ?? StudioTheme.textSecondary
        let title = StudioTheme.label(item.title, size: 13.5, weight: .medium)
        title.lineBreakMode = .byTruncatingMiddle
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let subtitle = StudioTheme.label(item.subtitle, size: 11.5, color: StudioTheme.textTertiary)
        subtitle.lineBreakMode = .byTruncatingTail
        subtitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let isAction: Bool
        if case .action = item.kind { isAction = true } else { isAction = false }
        let badge = InspectorChip(isAction ? "Action" : "Node", color: StudioTheme.textTertiary)
        for view in [icon, title, subtitle, badge] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 12),
            icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 18),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
            title.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            subtitle.leadingAnchor.constraint(equalTo: title.trailingAnchor, constant: 10),
            subtitle.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
            subtitle.trailingAnchor.constraint(lessThanOrEqualTo: badge.leadingAnchor, constant: -10),
            badge.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -12),
            badge.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }
}

private final class CommandPaletteRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        StudioTheme.accent.withAlphaComponent(0.22).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 1), xRadius: 8, yRadius: 8).fill()
    }

    override var isEmphasized: Bool {
        get { true }
        set {}
    }
}

extension NSLayoutConstraint {
    func withPriority(_ priority: NSLayoutConstraint.Priority) -> NSLayoutConstraint {
        self.priority = priority
        return self
    }
}
