import AppKit

/// The views the center panel can show, in toolbar order.
enum StudioViewMode: Int, CaseIterable {
    case global, local, groups, threeD, history, memory, tree, flow, canvas, symbols, cards

    var title: String {
        switch self {
        case .global: "Global"
        case .local: "Local"
        case .groups: "Groups"
        case .threeD: "3D"
        case .history: "History"
        case .memory: "Memory"
        case .tree: "Tree"
        case .flow: "Flow"
        case .canvas: "Canvas"
        case .symbols: "Symbols"
        case .cards: "Cards"
        }
    }

    var symbol: String {
        switch self {
        case .global: "circle.hexagongrid"
        case .local: "scope"
        case .groups: "circle.grid.2x2"
        case .threeD: "cube"
        case .history: "clock.arrow.circlepath"
        case .memory: "memorychip"
        case .tree: "list.bullet.indent"
        case .flow: "rectangle.connected.to.line.below"
        case .canvas: "rectangle.on.rectangle"
        case .symbols: "square.grid.3x3"
        case .cards: "rectangle.grid.1x2"
        }
    }

    var help: String {
        switch self {
        case .global: "Global graph: every node, laid out by forces"
        case .local: "Local graph: the selection and its neighborhood"
        case .groups: "Groups: clusters per module with color rules and filters"
        case .threeD: "3D graph: orbit around the whole map"
        case .history: "History: replay how the map grew over time"
        case .memory: "Memory graph: callers, the selection and callees"
        case .tree: "Tree: what runs from a trigger, with its conditions, branches and calls"
        case .flow: "Flow: the app's screens and the events that lead from one to another"
        case .canvas: "Canvas: the editable call map"
        case .symbols: "Canvas with symbol nodes"
        case .cards: "Canvas with card nodes"
        }
    }

    /// The force graph mode this view uses, or `nil` when it is not shown in the force graph.
    var graphMode: ForceGraphMode? {
        switch self {
        case .global: .global
        case .local: .local
        case .groups: .groups
        case .threeD: .threeD
        case .history: .history
        default: nil
        }
    }

    var usesCanvas: Bool { self == .canvas || self == .symbols || self == .cards }

    /// Whether the toolbar and the command palette offer this view. Canvas, Symbols and Cards are hidden for now;
    /// their code stays and ``GraphStudioViewController/setViewMode(_:)`` still shows them.
    static let showsCanvasViews = false

    /// The views the toolbar and the command palette offer, in toolbar order.
    static var offered: [StudioViewMode] { allCases.filter { showsCanvasViews || !$0.usesCanvas } }
}

/// A one-line toolbar of buttons in groups that shrinks from icon + title, to title only, to icon only so it always
/// fits the panel.
@MainActor
final class ModeToolbarView: NSView {
    enum Density { case full, titles, icons }

    private struct Item {
        let button: StudioTitlebarButton
        let symbol: String
        let endsGroup: Bool
    }

    private var items: [Item] = []
    private var separators: [NSView] = []
    private(set) var density = Density.full
    private let spacing: CGFloat = 4
    private let separatorWidth: CGFloat = 13

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 30) }

    func add(_ button: StudioTitlebarButton, symbol: String, endsGroup: Bool = false) {
        button.translatesAutoresizingMaskIntoConstraints = true
        addSubview(button)
        items.append(Item(button: button, symbol: symbol, endsGroup: endsGroup))
        if endsGroup {
            let separator = NSView()
            separator.wantsLayer = true
            separator.layer?.backgroundColor = StudioTheme.hairline.themed
            addSubview(separator)
            separators.append(separator)
        }
        needsLayout = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layoutItems()
    }

    override func layout() {
        super.layout()
        layoutItems()
    }

    private func width(of item: Item, _ density: Density) -> CGFloat {
        let text = (item.button.title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold)]).width
        switch density {
        case .full: return ceil(text) + 44
        case .titles: return ceil(text) + 22
        case .icons:
            let available = bounds.width - CGFloat(max(0, items.count - 1)) * spacing - CGFloat(separators.count) * separatorWidth
            return max(22, min(32, floor(available / CGFloat(max(1, items.count)))))
        }
    }

    private func totalWidth(_ density: Density) -> CGFloat {
        items.reduce(0) { $0 + width(of: $1, density) } + CGFloat(max(0, items.count - 1)) * spacing
            + CGFloat(separators.count) * separatorWidth
    }

    /// The width that shows every icon and title, and the one that shows only the titles.
    var fullWidth: CGFloat { totalWidth(.full) }
    var titlesWidth: CGFloat { totalWidth(.titles) }

    /// The width the toolbar takes of `available`: no more than its buttons need.
    func width(fitting available: CGFloat) -> CGFloat {
        if fullWidth <= available { return fullWidth }
        if titlesWidth <= available { return titlesWidth }
        let icons = CGFloat(items.count) * 32 + CGFloat(max(0, items.count - 1)) * spacing + CGFloat(separators.count) * separatorWidth
        return min(icons, available)
    }

    private func layoutItems() {
        let chosen = [Density.full, .titles, .icons].first { totalWidth($0) <= bounds.width } ?? .icons
        density = chosen
        var x: CGFloat = 0
        var separatorIndex = 0
        let top = (bounds.height - 30) / 2
        for item in items {
            let button = item.button
            switch chosen {
            case .full, .icons:
                button.image = NSImage(systemSymbolName: item.symbol, accessibilityDescription: button.title)?
                    .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
                button.imagePosition = chosen == .full ? .imageLeading : .imageOnly
            case .titles:
                button.image = nil
                button.imagePosition = .noImage
            }
            button.imageHugsTitle = true
            let width = width(of: item, chosen)
            button.frame = NSRect(x: x, y: top, width: width, height: 30)
            x += width + spacing
            if item.endsGroup && separatorIndex < separators.count {
                separators[separatorIndex].frame = NSRect(x: x + (separatorWidth - spacing) / 2 - 1, y: (bounds.height - 16) / 2,
                                                          width: 1, height: 16)
                separatorIndex += 1
                x += separatorWidth
            }
        }
    }
}
