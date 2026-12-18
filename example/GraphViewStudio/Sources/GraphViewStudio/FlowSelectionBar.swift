import AppKit

/// The pill floating over the Flow's selection, with what can be done to it.
@MainActor
final class FlowSelectionBar: NSStackView {
    enum Tool: String {
        case add, start, run, duplicate, disable, delete, more
    }

    /// A tool was clicked; its button anchors a menu.
    var onTool: ((Tool, NSButton) -> Void)?
    private(set) var tools: [Tool] = []
    private var isStart = false
    private var isDisabled = false

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 32, height: 32))
        orientation = .horizontal
        alignment = .centerY
        spacing = 1
        edgeInsets = NSEdgeInsets(top: 3, left: 3, bottom: 3, right: 3)
        StudioTheme.stylePanel(self, radius: 8, fill: StudioTheme.node)
        layer?.borderWidth = 0
        identifier = NSUserInterfaceItemIdentifier("flow.selectionBar")
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Shows `tools` in order, a thin line before the last, and sizes the bar to them.
    func show(_ tools: [Tool], isStart: Bool, isDisabled: Bool) {
        guard tools != self.tools || isStart != self.isStart || isDisabled != self.isDisabled else { return }
        self.tools = tools
        self.isStart = isStart
        self.isDisabled = isDisabled
        for view in arrangedSubviews { view.removeFromSuperview() }
        for tool in tools {
            if tool == .more {
                let line = NSView()
                line.wantsLayer = true
                line.layer?.backgroundColor = StudioTheme.divider.themed
                line.widthAnchor.constraint(equalToConstant: 1).isActive = true
                line.heightAnchor.constraint(equalToConstant: 16).isActive = true
                addArrangedSubview(line)
            }
            let (symbol, label) = look(of: tool)
            let button = StudioTitlebarButton(frame: .zero)
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
                .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
            button.toolTip = label
            button.setAccessibilityLabel(label)
            button.identifier = NSUserInterfaceItemIdentifier("flow.selection.\(tool.rawValue)")
            button.target = self
            button.action = #selector(clicked(_:))
            switch tool {
            case .add, .run: button.contentTintColor = StudioTheme.accent
            case .start: button.contentTintColor = isStart ? StudioTheme.accent : StudioTheme.textPrimary
            case .delete: button.contentTintColor = StudioTheme.danger
            default: break
            }
            button.widthAnchor.constraint(equalToConstant: 30).isActive = true
            button.heightAnchor.constraint(equalToConstant: 26).isActive = true
            addArrangedSubview(button)
        }
        setFrameSize(fittingSize)
    }

    /// A tool's button.
    func button(_ tool: Tool) -> NSButton? {
        arrangedSubviews.lazy.compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "flow.selection.\(tool.rawValue)" }
    }

    private func look(of tool: Tool) -> (symbol: String, label: String) {
        switch tool {
        case .add: ("plus", "Add to the selection (A)")
        case .start: isStart ? ("flag.fill", "Clear start screen") : ("flag", "Set as start screen")
        case .run: ("play.fill", "Simulator: run the planned interactions")
        case .duplicate: ("plus.square.on.square", "Duplicate (⌘D)")
        case .disable: isDisabled ? ("eye.slash", "Enable (D)") : ("eye", "Disable (D)")
        case .delete: ("trash", "Delete")
        case .more: ("ellipsis", "More")
        }
    }

    @objc private func clicked(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, let tool = Tool(rawValue: String(raw.dropFirst("flow.selection.".count))) else { return }
        onTool?(tool, sender)
    }

    // A press between the buttons is not one on the canvas.
    override func mouseDown(with event: NSEvent) {}
}
