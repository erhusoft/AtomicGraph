import AppKit

/// The tools floating over the bottom of the graph: rounded pills in a row for the command palette, the tools of the
/// view shown, and the zoom. A narrow graph drops the pieces that other controls and menus also offer.
@MainActor
final class StudioBottomBar: NSStackView {
    static let margin: CGFloat = 14
    static let pillHeight: CGFloat = 38
    /// What the bar covers from the bottom of the graph, with a margin above it.
    static let clearance = margin * 2 + pillHeight

    /// The tools of one kind of view; one set shows at a time.
    enum Tools: CaseIterable { case map, flow, tree }

    private var toolPills: [Tools: NSStackView] = [:]
    private let searchPill = StudioBottomBar.pill()
    private let zoomPill = StudioBottomBar.pill()
    private var optionalZoom: [NSView] = []
    private(set) var tools = Tools.map

    init(search: NSButton, tools: [Tools: [NSView]], zoom: [NSView], optionalZoom: [NSView]) {
        super.init(frame: .zero)
        orientation = .horizontal
        alignment = .centerY
        spacing = 8
        self.optionalZoom = optionalZoom
        searchPill.addArrangedSubview(search)
        addArrangedSubview(searchPill)
        for kind in Tools.allCases {
            let pill = Self.pill()
            for view in tools[kind] ?? [] { pill.addArrangedSubview(view) }
            toolPills[kind] = pill
            addArrangedSubview(pill)
        }
        for view in zoom { zoomPill.addArrangedSubview(view) }
        addArrangedSubview(zoomPill)
        setHuggingPriority(.required, for: .horizontal)
        show(.map)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Shows the tools of one kind of view.
    func show(_ tools: Tools) {
        self.tools = tools
        for (kind, pill) in toolPills { pill.isHidden = kind != tools }
    }

    /// Drops what is not essential until the bar fits `width`.
    func fit(width: CGFloat) {
        guard width > 0 else { return }
        for view in optionalZoom { view.isHidden = false }
        searchPill.isHidden = false
        zoomPill.isHidden = false
        guard fittingSize.width > width else { return }
        for view in optionalZoom { view.isHidden = true }
        guard fittingSize.width > width else { return }
        searchPill.isHidden = true
        guard fittingSize.width > width else { return }
        zoomPill.isHidden = true
    }

    private static func pill() -> NSStackView {
        let pill = NSStackView()
        pill.orientation = .horizontal
        pill.alignment = .centerY
        pill.spacing = 2
        pill.edgeInsets = NSEdgeInsets(top: 3, left: 3, bottom: 3, right: 3)
        pill.setHuggingPriority(.required, for: .horizontal)
        pill.wantsLayer = true
        pill.layer?.backgroundColor = StudioTheme.panel.themed
        pill.layer?.cornerRadius = 8
        pill.heightAnchor.constraint(equalToConstant: pillHeight).isActive = true
        return pill
    }
}

extension StudioTitlebarButton {
    /// A square button with a symbol, for the title bar and the bottom bar.
    static func icon(_ symbol: String, _ label: String, target: AnyObject?, action: Selector?) -> StudioTitlebarButton {
        let control = StudioTitlebarButton(frame: .zero)
        control.target = target
        control.action = action
        control.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
        control.toolTip = label
        control.setAccessibilityLabel(label)
        control.widthAnchor.constraint(equalToConstant: 36).isActive = true
        control.heightAnchor.constraint(equalToConstant: 32).isActive = true
        return control
    }

    /// A tab of the title bar's leading edge: a symbol over its title, on a raised background while selected.
    static func tab(_ symbol: String, _ title: String, label: String, target: AnyObject?, action: Selector?) -> StudioTitlebarButton {
        let control = StudioTitlebarButton(frame: .zero)
        control.title = title
        control.font = StudioTheme.font(10.5, .medium)
        control.target = target
        control.action = action
        control.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
        control.imagePosition = .imageAbove
        control.contentTintColor = StudioTheme.textSecondary
        control.selectedBackgroundColor = StudioTheme.panel
        control.toolTip = label
        control.setAccessibilityLabel(label)
        control.widthAnchor.constraint(equalToConstant: 58).isActive = true
        control.heightAnchor.constraint(equalToConstant: 38).isActive = true
        return control
    }
}
