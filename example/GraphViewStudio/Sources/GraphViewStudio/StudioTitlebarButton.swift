import AppKit

@MainActor
class StudioTitlebarButton: NSButton {
    override var alignmentRectInsets: NSEdgeInsets {
        NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
    }

    var isSelected = false {
        didSet { updateAppearance() }
    }

    var selectedBackgroundColor = StudioTheme.controlSelected {
        didSet { updateAppearance() }
    }

    /// The background while neither selected nor hovered.
    var restingBackgroundColor = NSColor.clear {
        didSet { updateAppearance() }
    }

    var selectedBorderColor: NSColor? {
        didSet { updateAppearance() }
    }

    private var isHovered = false
    private var tracking: NSTrackingArea?

    override var isEnabled: Bool {
        didSet { updateAppearance() }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        imagePosition = .imageOnly
        wantsLayer = true
        layer?.cornerRadius = 6
        contentTintColor = StudioTheme.textPrimary
        updateAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateAppearance()
    }

    private func updateAppearance() {
        let color: NSColor
        if isEnabled && isSelected {
            color = selectedBackgroundColor
        } else if isEnabled && isHovered {
            color = StudioTheme.ink.withAlphaComponent(0.08)
        } else {
            color = restingBackgroundColor
        }
        layer?.backgroundColor = color.themed
        layer?.borderColor = isEnabled && isSelected ? selectedBorderColor?.themed : nil
        layer?.borderWidth = isEnabled && isSelected && selectedBorderColor != nil ? 1 : 0
        alphaValue = isEnabled ? 1 : 0.45
    }
}
