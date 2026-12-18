import AppKit

/// The graph's filters (what is shown) and simulation settings (how it moves), shown in a popover from the toolbar.
/// Every control writes through ``ForceGraphView``'s options API, so the popover, the command palette and the
/// per-mode panels always agree.
@MainActor
final class GraphOptionsViewController: NSViewController {
    private weak var graph: ForceGraphView?
    private let stack = NSStackView()
    private let groupsStack = NSStackView()
    private let typesStack = NSStackView()
    /// The map's node types: count and whether hidden. Set by the studio; `nil` hides the section.
    var nodeTypes: (() -> [(type: GraphNodeType, count: Int, hidden: Bool)])?
    var onNodeTypeToggled: ((String, Bool) -> Void)?
    private let linkTypesStack = NSStackView()
    /// The map's link types: count and whether hidden.
    var linkTypes: (() -> [(type: GraphLinkType, count: Int, hidden: Bool)])?
    var onLinkTypeToggled: ((String, Bool) -> Void)?
    private var filterButtons: [(key: WritableKeyPath<ForceGraphFilters, Bool>, button: NSButton)] = []
    private var sliders: [(key: WritableKeyPath<ForceGraphSettings, Double>, slider: NSSlider)] = []
    private var showsAllGroups = false

    static let filterItems: [(title: String, key: WritableKeyPath<ForceGraphFilters, Bool>)] = [
        ("Files", \.showFiles), ("Functions", \.showFunctions), ("Orphans", \.showOrphans),
        ("Labels", \.showLabels), ("Arrows", \.showArrows),
    ]

    static let forceItems: [(title: String, key: WritableKeyPath<ForceGraphSettings, Double>)] = [
        ("Center force", \.centerForce), ("Group force", \.groupForce), ("Repel force", \.repelForce),
        ("Link strength", \.linkStrength), ("Link distance", \.linkDistance),
    ]

    static let displayItems: [(title: String, key: WritableKeyPath<ForceGraphSettings, Double>)] = [
        ("Node size", \.nodeSize), ("Line thickness", \.lineThickness),
    ]

    init(graph: ForceGraphView) {
        self.graph = graph
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        guard !isViewLoaded else { return }
        let root = NSView()
        StudioTheme.follow(root)
        // The studio's own panel color, so the section labels keep their contrast over the system popover material.
        root.wantsLayer = true
        root.layer?.backgroundColor = StudioTheme.sidebar.themed
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            stack.widthAnchor.constraint(equalToConstant: 460),
        ])

        let columns = NSStackView()
        columns.orientation = .horizontal
        columns.alignment = .top
        columns.distribution = .fillEqually
        columns.spacing = 18
        let filters = section()
        let settings = section()
        columns.addArrangedSubview(filters)
        columns.addArrangedSubview(settings)
        stack.addArrangedSubview(columns)
        columns.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28).isActive = true

        filters.addArrangedSubview(StudioTheme.sectionLabel("Show"))
        for item in Self.filterItems {
            let box = FlowToggleButton(title: item.title, isOn: false, target: self, action: #selector(filterToggled(_:)))
            box.identifier = NSUserInterfaceItemIdentifier(item.title)
            filterButtons.append((item.key, box))
            filters.addArrangedSubview(box)
            box.widthAnchor.constraint(equalTo: filters.widthAnchor).isActive = true
        }
        filters.setCustomSpacing(14, after: filterButtons.last!.button)
        filters.addArrangedSubview(StudioTheme.sectionLabel("Node Types"))
        typesStack.orientation = .vertical
        typesStack.alignment = .leading
        typesStack.spacing = 2
        filters.addArrangedSubview(typesStack)
        typesStack.widthAnchor.constraint(equalTo: filters.widthAnchor).isActive = true
        filters.setCustomSpacing(14, after: typesStack)
        filters.addArrangedSubview(StudioTheme.sectionLabel("Link Types"))
        linkTypesStack.orientation = .vertical
        linkTypesStack.alignment = .leading
        linkTypesStack.spacing = 2
        filters.addArrangedSubview(linkTypesStack)
        linkTypesStack.widthAnchor.constraint(equalTo: filters.widthAnchor).isActive = true
        filters.setCustomSpacing(14, after: linkTypesStack)
        filters.addArrangedSubview(StudioTheme.sectionLabel("Groups"))
        groupsStack.orientation = .vertical
        groupsStack.alignment = .leading
        groupsStack.spacing = 2
        filters.addArrangedSubview(groupsStack)
        groupsStack.widthAnchor.constraint(equalTo: filters.widthAnchor).isActive = true

        settings.addArrangedSubview(StudioTheme.sectionLabel("Forces"))
        for item in Self.forceItems { addSlider(item.title, item.key, to: settings) }
        settings.addArrangedSubview(StudioTheme.sectionLabel("Display"))
        for item in Self.displayItems { addSlider(item.title, item.key, to: settings) }
        let actions = NSStackView(views: [
            ForceGraphPill(title: "Animate", symbol: "play.fill", target: self, action: #selector(reheat(_:))),
            ForceGraphPill(title: "Reset", symbol: "arrow.counterclockwise", target: self, action: #selector(resetSettings(_:))),
        ])
        actions.orientation = .horizontal
        actions.spacing = 6
        settings.addArrangedSubview(actions)
        view = root
        refresh()
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        refresh()
    }

    private func section() -> NSStackView {
        let section = NSStackView()
        section.orientation = .vertical
        section.alignment = .leading
        section.spacing = 6
        return section
    }

    private func addSlider(_ title: String, _ key: WritableKeyPath<ForceGraphSettings, Double>, to section: NSStackView) {
        let label = StudioTheme.label(title, size: 11.5, color: StudioTheme.textSecondary)
        let slider = NSSlider(value: 0, minValue: 0, maxValue: 1, target: self, action: #selector(sliderChanged(_:)))
        slider.controlSize = .small
        slider.isContinuous = true
        slider.identifier = NSUserInterfaceItemIdentifier(title)
        slider.setAccessibilityLabel(title)
        sliders.append((key, slider))
        section.addArrangedSubview(label)
        section.addArrangedSubview(slider)
        section.setCustomSpacing(2, after: label)
        slider.widthAnchor.constraint(equalTo: section.widthAnchor).isActive = true
    }

    /// Reads the current filters, settings and groups back from the graph.
    func refresh() {
        guard isViewLoaded, let graph else { return }
        for item in filterButtons { item.button.state = graph.model.filters[keyPath: item.key] ? .on : .off }
        for item in sliders { item.slider.doubleValue = graph.model.settings[keyPath: item.key] }
        rebuildGroups()
        rebuildTypes()
        rebuildLinkTypes()
    }

    private func rebuildLinkTypes() {
        for view in linkTypesStack.arrangedSubviews {
            linkTypesStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let types = linkTypes?() ?? []
        for entry in types {
            let color = entry.type.colorHex.flatMap(NodeAppearance.color(from:)) ?? StudioTheme.textTertiary
            let row = ForceGraphGroupRow(name: entry.type.name, count: entry.count, color: color, enabled: !entry.hidden,
                                         target: self, action: #selector(linkTypeToggled(_:)))
            row.identifier = NSUserInterfaceItemIdentifier("link:" + entry.type.id)
            linkTypesStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: linkTypesStack.widthAnchor).isActive = true
        }
        if types.isEmpty {
            linkTypesStack.addArrangedSubview(StudioTheme.label("Open a map to filter links", size: 11, color: StudioTheme.textTertiary))
        }
    }

    @objc private func linkTypeToggled(_ sender: ForceGraphGroupRow) {
        guard let id = sender.identifier?.rawValue.replacingOccurrences(of: "link:", with: "") else { return }
        onLinkTypeToggled?(id, sender.isOn)
    }

    private func rebuildTypes() {
        for view in typesStack.arrangedSubviews {
            typesStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let types = nodeTypes?() ?? []
        for entry in types {
            let color = entry.type.colorHex.flatMap(NodeAppearance.color(from:)) ?? StudioTheme.neutralNode
            let row = ForceGraphGroupRow(name: entry.type.name, count: entry.count, color: color, enabled: !entry.hidden,
                                         target: self, action: #selector(typeToggled(_:)))
            row.identifier = NSUserInterfaceItemIdentifier("type:" + entry.type.id)
            typesStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: typesStack.widthAnchor).isActive = true
        }
        if types.isEmpty {
            typesStack.addArrangedSubview(StudioTheme.label("Open a map to filter by type", size: 11, color: StudioTheme.textTertiary))
        }
    }

    @objc private func typeToggled(_ sender: ForceGraphGroupRow) {
        guard let id = sender.identifier?.rawValue.replacingOccurrences(of: "type:", with: "") else { return }
        onNodeTypeToggled?(id, sender.isOn)
    }

    private func rebuildGroups() {
        guard let graph else { return }
        for view in groupsStack.arrangedSubviews {
            groupsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let groups = graph.model.groups
        let hidden = graph.model.hiddenGroups
        for group in groups.prefix(showsAllGroups ? groups.count : 10) {
            let row = ForceGraphGroupRow(name: group.name, count: group.count,
                                         color: StudioTheme.groupPalette[group.colorIndex % StudioTheme.groupPalette.count],
                                         enabled: !hidden.contains(group.name), target: self, action: #selector(groupToggled(_:)))
            groupsStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: groupsStack.widthAnchor).isActive = true
        }
        if groups.count > 10 {
            let more = NSButton(title: showsAllGroups ? "Show fewer" : "Show all \(groups.count) groups", target: self,
                                action: #selector(toggleAllGroups))
            more.isBordered = false
            more.font = StudioTheme.font(11, .medium)
            more.contentTintColor = StudioTheme.accent
            groupsStack.addArrangedSubview(more)
        }
        if groups.isEmpty {
            groupsStack.addArrangedSubview(StudioTheme.label("No groups yet", size: 11, color: StudioTheme.textTertiary))
        }
    }

    // MARK: Lookup (tests and accessibility)

    func checkbox(titled title: String) -> NSButton? { filterButtons.first { $0.button.title == title }?.button }
    func slider(titled title: String) -> NSSlider? { sliders.first { $0.slider.identifier?.rawValue == title }?.slider }
    func linkTypeRow(named name: String) -> ForceGraphGroupRow? {
        linkTypesStack.arrangedSubviews.compactMap { $0 as? ForceGraphGroupRow }.first { $0.name == name }
    }
    func nodeTypeRow(named name: String) -> ForceGraphGroupRow? {
        typesStack.arrangedSubviews.compactMap { $0 as? ForceGraphGroupRow }.first { $0.name == name }
    }
    func groupRow(named name: String) -> ForceGraphGroupRow? {
        groupsStack.arrangedSubviews.compactMap { $0 as? ForceGraphGroupRow }.first { $0.name == name }
    }

    // MARK: Actions

    @objc private func filterToggled(_ sender: NSButton) {
        guard let key = filterButtons.first(where: { $0.button === sender })?.key else { return }
        graph?.setFilter(key, to: sender.state == .on)
    }

    @objc private func sliderChanged(_ sender: NSSlider) {
        guard let key = sliders.first(where: { $0.slider === sender })?.key else { return }
        graph?.setSetting(key, to: sender.doubleValue)
    }

    @objc private func groupToggled(_ sender: ForceGraphGroupRow) {
        guard let graph else { return }
        graph.setGroup(sender.name, hidden: !graph.model.hiddenGroups.contains(sender.name))
        rebuildGroups()
    }

    @objc private func toggleAllGroups() {
        showsAllGroups.toggle()
        rebuildGroups()
    }

    @objc func reheat(_ sender: Any?) { graph?.reheat() }

    @objc func resetSettings(_ sender: Any?) {
        graph?.resetSettings()
        refresh()
    }
}
