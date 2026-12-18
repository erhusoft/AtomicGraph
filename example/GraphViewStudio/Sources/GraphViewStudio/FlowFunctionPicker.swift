import AppKit

/// Searches the current map and chooses one imported declaration for a planned call.
@MainActor
final class FlowFunctionPicker: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    let searchField = NSSearchField(frame: .zero)
    let chooseButton = NSButton(title: "Choose Function", target: nil, action: nil)
    private(set) var results: [FlowFunctionCatalog.Choice] = []

    private let catalog: FlowFunctionCatalog
    private let initial: FlowFunctionReference?
    private let table = NSTableView(frame: .zero)
    private let emptyLabel = NSTextField(labelWithString: "No matching functions")
    private let onChoose: (FlowFunctionReference) -> Void

    init(catalog: FlowFunctionCatalog, selected: FlowFunctionReference?, onChoose: @escaping (FlowFunctionReference) -> Void) {
        self.catalog = catalog
        self.initial = selected.flatMap { catalog.resolve($0).choice?.reference }
        self.onChoose = onChoose
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = NSSize(width: 444, height: 302)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        view = NSView(frame: NSRect(origin: .zero, size: preferredContentSize))
        view.wantsLayer = true
        view.layer?.backgroundColor = StudioTheme.sidebar.themed
        searchField.placeholderString = "Search functions by name, signature, or file"
        searchField.setAccessibilityLabel("Search imported functions")
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(filter)

        let scroll = NSScrollView(frame: .zero)
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        table.headerView = nil
        table.backgroundColor = .clear
        table.rowHeight = 40
        table.style = .inset
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(chooseClickedRow)
        table.setAccessibilityLabel("Imported functions")
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("function"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        scroll.documentView = table

        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.isHidden = true
        chooseButton.bezelStyle = .rounded
        chooseButton.target = self
        chooseButton.action = #selector(choose)
        chooseButton.keyEquivalent = "\r"
        for child in [searchField, scroll, emptyLabel, chooseButton] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(child)
        }
        NSLayoutConstraint.activate([
            searchField.topAnchor.constraint(equalTo: view.topAnchor, constant: 12),
            searchField.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            searchField.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            scroll.bottomAnchor.constraint(equalTo: chooseButton.topAnchor, constant: -8),
            emptyLabel.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            chooseButton.trailingAnchor.constraint(equalTo: searchField.trailingAnchor),
            chooseButton.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12),
        ])
        filter()
        if let initial, let row = results.firstIndex(where: { $0.reference == initial }) { select(row) }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(searchField)
    }

    @objc private func filter() {
        let selection = selectedChoice?.id
        results = catalog.matching(searchField.stringValue)
        table.reloadData()
        emptyLabel.isHidden = !results.isEmpty
        let row = results.firstIndex(where: { $0.id == selection }) ?? results.indices.first
        if let row { select(row) }
        updateChooseButton()
    }

    private var selectedChoice: FlowFunctionCatalog.Choice? {
        results.indices.contains(table.selectedRow) ? results[table.selectedRow] : nil
    }

    private func select(_ row: Int) {
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    private func updateChooseButton() {
        chooseButton.isEnabled = selectedChoice.map { catalog.resolve($0.reference).choice != nil } ?? false
    }

    @objc private func choose() {
        guard let reference = selectedChoice?.reference, catalog.resolve(reference).choice != nil else { return }
        onChoose(reference)
    }

    @objc private func chooseClickedRow() {
        guard results.indices.contains(table.clickedRow) else { return }
        choose()
    }

    func controlTextDidChange(_ notification: Notification) { filter() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)):
            choose()
        case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)):
            guard !results.isEmpty else { return true }
            let offset = commandSelector == #selector(NSResponder.moveUp(_:)) ? -1 : 1
            select(min(max(table.selectedRow + offset, 0), results.count - 1))
        default:
            return false
        }
        return true
    }

    func numberOfRows(in tableView: NSTableView) -> Int { results.count }

    func tableViewSelectionDidChange(_ notification: Notification) { updateChooseButton() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let choice = results[row]
        let ambiguous = catalog.resolve(choice.reference) == .ambiguous
        let title = NSTextField(labelWithString: choice.title)
        title.font = .systemFont(ofSize: 12, weight: .medium)
        title.lineBreakMode = .byTruncatingTail
        let source = NSTextField(labelWithString: choice.location + (ambiguous ? " · Duplicate signature in this file" : ""))
        source.font = .systemFont(ofSize: 10.5)
        source.textColor = .secondaryLabelColor
        source.lineBreakMode = .byTruncatingMiddle
        let cell = NSTableCellView(frame: .zero)
        let content = NSStackView(views: [title, source])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 2
        content.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(content)
        cell.toolTip = title.stringValue + "\n" + source.stringValue
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
            content.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
            content.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            title.widthAnchor.constraint(equalTo: content.widthAnchor),
            source.widthAnchor.constraint(equalTo: content.widthAnchor),
        ])
        return cell
    }
}
