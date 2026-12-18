import AppKit

@MainActor
final class RecentMapsStore {
    private let defaults: UserDefaults
    private let key = "GraphViewStudio.recentMaps"
    private let limit = 20

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var urls: [URL] {
        (defaults.stringArray(forKey: key) ?? []).map { URL(fileURLWithPath: $0).standardizedFileURL }
    }

    func record(_ url: URL) {
        let url = url.standardizedFileURL
        let recent = [url] + urls.filter { $0 != url }
        defaults.set(Array(recent.prefix(limit)).map(\.path), forKey: key)
    }

    func remove(_ url: URL) {
        defaults.set(urls.filter { $0 != url.standardizedFileURL }.map(\.path), forKey: key)
    }
}

@MainActor
final class WelcomeViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    var onOpenRecent: ((URL) -> Void)?
    var onOpen: (() -> Void)?
    var onNew: (() -> Void)?
    var onGenerate: (() -> Void)?
    private(set) var recentURLs: [URL] = []

    private let history: RecentMapsStore
    private let table = NSTableView()
    private let emptyLabel = NSTextField(labelWithString: "No recent maps")
    private let openRecentButton = NSButton(title: "Open Selected", target: nil, action: nil)
    private let removeButton = NSButton(title: "Remove from Recents", target: nil, action: nil)
    private let openButton = NSButton(title: "Open Existing Map…", target: nil, action: nil)
    private let newButton = NSButton(title: "New Empty Map", target: nil, action: nil)
    private let generateButton = NSButton(title: "Map Swift Code…", target: nil, action: nil)
    private let progress = NSProgressIndicator()
    private let progressLabel = NSTextField(labelWithString: "Generating map…")

    init(history: RecentMapsStore) {
        self.history = history
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        view = NSView()
        view.wantsLayer = true
        StudioTheme.follow(view)
        view.layer?.backgroundColor = StudioTheme.window.themed

        let left = NSStackView()
        left.orientation = .vertical
        left.alignment = .leading
        left.spacing = 10
        left.translatesAutoresizingMaskIntoConstraints = false

        let constellation = WelcomeConstellationView()
        constellation.translatesAutoresizingMaskIntoConstraints = false
        constellation.heightAnchor.constraint(equalToConstant: 150).isActive = true
        left.addArrangedSubview(constellation)
        left.setCustomSpacing(18, after: constellation)

        let title = NSTextField(labelWithString: "GraphView Studio")
        title.font = StudioTheme.font(28, .bold)
        title.textColor = StudioTheme.textPrimary
        let description = NSTextField(wrappingLabelWithString:
            "Explore Swift code as a living graph, powered by AtomicGraph. Create an empty map, map a source folder or open a saved one.")
        description.textColor = StudioTheme.textSecondary
        description.font = StudioTheme.font(13)
        left.addArrangedSubview(title)
        left.addArrangedSubview(description)
        left.setCustomSpacing(24, after: description)
        let cards: [(NSButton, String, String, String, Selector)] = [
            (generateButton, "wand.and.stars", "Map Swift Code…", "Parse a folder and build its call graph", #selector(generateTapped)),
            (openButton, "folder", "Open Existing Map…", "Continue from a saved .json map", #selector(openTapped)),
            (newButton, "plus.square.dashed", "New Empty Map", "Start from a blank canvas", #selector(newTapped)),
        ]
        for (index, card) in cards.enumerated() {
            let (button, symbol, heading, detail, action) = card
            WelcomeActionStyle.apply(to: button, symbol: symbol, title: heading, detail: detail,
                                     accent: StudioTheme.groupPalette[index])
            button.target = self
            button.action = action
            left.addArrangedSubview(button)
            button.widthAnchor.constraint(equalTo: left.widthAnchor).isActive = true
        }
        progress.style = .spinning
        progress.controlSize = .small
        progress.isDisplayedWhenStopped = false
        left.addArrangedSubview(progress)
        progressLabel.textColor = StudioTheme.textSecondary
        progressLabel.isHidden = true
        left.addArrangedSubview(progressLabel)

        let right = NSStackView()
        right.orientation = .vertical
        right.alignment = .leading
        right.spacing = 10
        right.edgeInsets = NSEdgeInsets(top: 18, left: 18, bottom: 18, right: 18)
        StudioTheme.stylePanel(right, radius: 14, fill: StudioTheme.sidebar)
        right.translatesAutoresizingMaskIntoConstraints = false
        let heading = NSTextField(labelWithString: "Recent Maps")
        heading.font = StudioTheme.font(15, .semibold)
        heading.textColor = StudioTheme.textPrimary
        right.addArrangedSubview(heading)
        emptyLabel.textColor = StudioTheme.textTertiary
        right.addArrangedSubview(emptyLabel)

        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("recent")))
        table.headerView = nil
        table.rowHeight = 52
        table.backgroundColor = .clear
        table.intercellSpacing = NSSize(width: 0, height: 4)
        table.style = .plain
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(openDoubleClicked)
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        right.addArrangedSubview(scroll)
        let controls = NSStackView()
        controls.orientation = .horizontal
        controls.spacing = 8
        openRecentButton.target = self
        openRecentButton.action = #selector(openSelected)
        removeButton.target = self
        removeButton.action = #selector(removeSelected)
        for button in [openRecentButton, removeButton] {
            button.bezelStyle = .rounded
            button.controlSize = .large
            controls.addArrangedSubview(button)
        }
        openRecentButton.keyEquivalent = "\r"
        right.addArrangedSubview(controls)

        view.addSubview(left)
        view.addSubview(right)
        NSLayoutConstraint.activate([
            left.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 48),
            left.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: 10),
            left.widthAnchor.constraint(equalToConstant: 340),
            constellation.widthAnchor.constraint(equalTo: left.widthAnchor),
            description.widthAnchor.constraint(equalTo: left.widthAnchor),
            right.leadingAnchor.constraint(equalTo: left.trailingAnchor, constant: 44),
            right.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -36),
            right.topAnchor.constraint(equalTo: view.topAnchor, constant: 52),
            right.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -36),
            scroll.widthAnchor.constraint(equalTo: right.widthAnchor, constant: -36),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 200),
        ])
        refreshHistory()
    }

    func refreshHistory() {
        recentURLs = history.urls
        guard isViewLoaded else { return }
        table.reloadData()
        emptyLabel.isHidden = !recentURLs.isEmpty
        updateSelection()
    }

    func setGenerating(_ generating: Bool) {
        loadViewIfNeeded()
        generateButton.isEnabled = !generating
        newButton.isEnabled = !generating
        openButton.isEnabled = !generating
        table.isEnabled = !generating
        progressLabel.isHidden = !generating
        if generating { progress.startAnimation(nil) } else { progress.stopAnimation(nil) }
        updateSelection()
    }

    func openRecent(at index: Int) {
        guard recentURLs.indices.contains(index) else { return }
        onOpenRecent?(recentURLs[index])
    }

    func numberOfRows(in tableView: NSTableView) -> Int { recentURLs.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let url = recentURLs[row]
        let cell = NSTableCellView()
        let icon = NSImageView(image: NSImage(systemSymbolName: "point.3.connected.trianglepath.dotted", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .medium)) ?? NSImage())
        icon.contentTintColor = StudioTheme.groupPalette[row % StudioTheme.groupPalette.count]
        let badge = NSView()
        badge.wantsLayer = true
        badge.layer?.cornerRadius = 8
        badge.layer?.backgroundColor = StudioTheme.control.themed
        let name = NSTextField(labelWithString: url.deletingPathExtension().lastPathComponent)
        name.font = StudioTheme.font(13, .semibold)
        name.textColor = StudioTheme.textPrimary
        name.lineBreakMode = .byTruncatingMiddle
        let path = NSTextField(labelWithString: url.deletingLastPathComponent().path)
        path.font = StudioTheme.font(11)
        path.textColor = StudioTheme.textTertiary
        path.lineBreakMode = .byTruncatingMiddle
        for view in [badge, icon, name, path] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(view)
        }
        NSLayoutConstraint.activate([
            badge.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
            badge.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            badge.widthAnchor.constraint(equalToConstant: 34),
            badge.heightAnchor.constraint(equalToConstant: 34),
            icon.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
            name.leadingAnchor.constraint(equalTo: badge.trailingAnchor, constant: 12),
            name.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
            name.bottomAnchor.constraint(equalTo: cell.centerYAnchor, constant: 1),
            path.leadingAnchor.constraint(equalTo: name.leadingAnchor),
            path.trailingAnchor.constraint(equalTo: name.trailingAnchor),
            path.topAnchor.constraint(equalTo: cell.centerYAnchor, constant: 3),
        ])
        cell.toolTip = url.path
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        WelcomeRecentRowView()
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateSelection() }

    private func updateSelection() {
        let enabled = table.isEnabled && recentURLs.indices.contains(table.selectedRow)
        openRecentButton.isEnabled = enabled
        removeButton.isEnabled = enabled
    }

    @objc private func openSelected() {
        openRecent(at: table.selectedRow)
    }

    @objc private func openDoubleClicked() { openRecent(at: table.clickedRow) }

    @objc private func removeSelected() {
        guard recentURLs.indices.contains(table.selectedRow) else { return }
        history.remove(recentURLs[table.selectedRow])
        refreshHistory()
    }

    @objc private func openTapped() { onOpen?() }
    @objc private func newTapped() { onNew?() }
    @objc private func generateTapped() { onGenerate?() }
}

private final class WelcomeRecentRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        StudioTheme.controlSelected.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 1), xRadius: 9, yRadius: 9).fill()
    }
}

/// Turns a plain button into a large action card: tinted icon, title and one-line description.
@MainActor
enum WelcomeActionStyle {
    static func apply(to button: NSButton, symbol: String, title: String, detail: String, accent: NSColor) {
        button.title = ""
        button.isBordered = false
        button.setAccessibilityLabel(title)
        button.toolTip = detail
        StudioTheme.styleControl(button, radius: 12)
        button.heightAnchor.constraint(equalToConstant: 58).isActive = true
        let badge = NSView()
        badge.wantsLayer = true
        badge.layer?.cornerRadius = 9
        badge.layer?.backgroundColor = accent.withAlphaComponent(0.15).themed
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .semibold)) ?? NSImage())
        icon.contentTintColor = accent
        let heading = StudioTheme.label(title, size: 13, weight: .semibold)
        let caption = StudioTheme.label(detail, size: 11.5, color: StudioTheme.textTertiary)
        let chevron = NSImageView(image: NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold)) ?? NSImage())
        chevron.contentTintColor = StudioTheme.textTertiary
        for view in [badge, icon, heading, caption, chevron] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            button.addSubview(view)
        }
        NSLayoutConstraint.activate([
            badge.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: 12),
            badge.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            badge.widthAnchor.constraint(equalToConstant: 34),
            badge.heightAnchor.constraint(equalToConstant: 34),
            icon.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
            heading.leadingAnchor.constraint(equalTo: badge.trailingAnchor, constant: 12),
            heading.bottomAnchor.constraint(equalTo: button.centerYAnchor, constant: 1),
            heading.trailingAnchor.constraint(lessThanOrEqualTo: chevron.leadingAnchor, constant: -8),
            caption.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
            caption.topAnchor.constraint(equalTo: button.centerYAnchor, constant: 3),
            caption.trailingAnchor.constraint(lessThanOrEqualTo: chevron.leadingAnchor, constant: -8),
            chevron.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -14),
            chevron.centerYAnchor.constraint(equalTo: button.centerYAnchor),
        ])
    }
}

/// A small decorative glowing graph drawn from a fixed seed (no simulation needed).
@MainActor
final class WelcomeConstellationView: NSView {
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        func random() -> CGFloat {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return CGFloat(seed >> 33) / CGFloat(UInt32.max >> 1)
        }
        let hubs: [(CGPoint, Int)] = [
            (CGPoint(x: bounds.width * 0.22, y: bounds.height * 0.45), 0),
            (CGPoint(x: bounds.width * 0.52, y: bounds.height * 0.30), 1),
            (CGPoint(x: bounds.width * 0.78, y: bounds.height * 0.58), 2),
            (CGPoint(x: bounds.width * 0.45, y: bounds.height * 0.78), 3),
        ]
        var points: [(CGPoint, Int, CGFloat)] = []
        for (center, group) in hubs {
            points.append((center, group, 7))
            for _ in 0..<9 {
                let angle = random() * .pi * 2
                let distance = 18 + random() * 30
                points.append((CGPoint(x: center.x + cos(angle) * distance, y: center.y + sin(angle) * distance * 0.8),
                               group, 2 + random() * 2))
            }
        }
        context.setLineWidth(0.8)
        for (index, point) in points.enumerated() {
            let hub = hubs[point.1].0
            context.setStrokeColor(StudioTheme.groupPalette[point.1].withAlphaComponent(0.35).cgColor)
            context.move(to: hub)
            context.addLine(to: point.0)
            context.strokePath()
            if index % 10 == 0 {
                let next = hubs[(point.1 + 1) % hubs.count].0
                context.setStrokeColor(StudioTheme.neutralNode.withAlphaComponent(0.22).cgColor)
                context.move(to: point.0)
                context.addLine(to: next)
                context.strokePath()
            }
        }
        for (point, group, radius) in points {
            let color = StudioTheme.groupPalette[group]
            context.setFillColor(color.withAlphaComponent(0.14).cgColor)
            context.fillEllipse(in: CGRect(x: point.x - radius * 2.6, y: point.y - radius * 2.6, width: radius * 5.2, height: radius * 5.2))
            context.setShadow(offset: .zero, blur: 8, color: color.withAlphaComponent(0.8).cgColor)
            context.setFillColor(color.cgColor)
            context.fillEllipse(in: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2))
            context.setShadow(offset: .zero, blur: 0, color: nil)
        }
    }
}
