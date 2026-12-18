import AppKit

/// A module as a pill: a dot in the module's color, its name and its node count. A shown module is tinted with its
/// color; a hidden one is only outlined and dimmed.
@MainActor
final class ModuleTagButton: NSButton {
    static let height: CGFloat = 24
    let module: String
    let count: Int
    let tagColor: NSColor
    var isOn: Bool {
        didSet {
            setAccessibilityValue(isOn ? 1 : 0)
            needsDisplay = true
        }
    }
    private var isHovered = false {
        didSet { needsDisplay = true }
    }

    init(module: String, count: Int, color: NSColor, isOn: Bool) {
        self.module = module
        self.count = count
        tagColor = color
        self.isOn = isOn
        super.init(frame: .zero)
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        identifier = NSUserInterfaceItemIdentifier("tag:\(module)")
        toolTip = "\(module): click to show or hide · ⌥-click to show only this module"
        setAccessibilityRole(.checkBox)
        setAccessibilityLabel("\(module), \(count) nodes")
        setAccessibilityValue(isOn ? 1 : 0)
        frame.size = intrinsicContentSize
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var nameAttributes: [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
         .foregroundColor: isOn ? NSColor.labelColor : NSColor.tertiaryLabelColor]
    }

    private var countAttributes: [NSAttributedString.Key: Any] {
        [.font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular),
         .foregroundColor: isOn ? NSColor.secondaryLabelColor : NSColor.quaternaryLabelColor]
    }

    override var intrinsicContentSize: NSSize {
        let name = (module as NSString).size(withAttributes: nameAttributes).width
        let number = ("\(count)" as NSString).size(withAttributes: countAttributes).width
        return NSSize(width: ceil(10 + 7 + 6 + name + 6 + number + 10), height: Self.height)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func draw(_ dirtyRect: NSRect) {
        let pill = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: bounds.height / 2,
                                yRadius: bounds.height / 2)
        if isOn {
            tagColor.withAlphaComponent(isHovered ? 0.26 : 0.18).setFill()
            pill.fill()
            tagColor.withAlphaComponent(0.55).setStroke()
        } else {
            NSColor.labelColor.withAlphaComponent(isHovered ? 0.06 : 0).setFill()
            pill.fill()
            NSColor.labelColor.withAlphaComponent(0.14).setStroke()
        }
        pill.lineWidth = 1
        pill.stroke()

        let dot = NSRect(x: 10, y: bounds.midY - 3.5, width: 7, height: 7)
        tagColor.withAlphaComponent(isOn ? 1 : 0.35).setFill()
        NSBezierPath(ovalIn: dot).fill()
        let name = NSAttributedString(string: module, attributes: nameAttributes)
        let nameSize = name.size()
        name.draw(at: NSPoint(x: dot.maxX + 6, y: bounds.midY - nameSize.height / 2))
        let number = NSAttributedString(string: "\(count)", attributes: countAttributes)
        let numberSize = number.size()
        number.draw(at: NSPoint(x: dot.maxX + 6 + nameSize.width + 6, y: bounds.midY - numberSize.height / 2))
    }
}

/// Lays its subviews out left to right, wrapping to a new line when the width runs out.
@MainActor
final class TagFlowView: NSView {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6
    /// Called when the wrapped height changes, so a container can resize.
    var onHeightChange: ((CGFloat) -> Void)?
    private(set) var contentHeight: CGFloat = 0

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: contentHeight) }

    func setTags(_ tags: [NSView]) {
        subviews.forEach { $0.removeFromSuperview() }
        tags.forEach(addSubview)
        needsLayout = true
        layoutTags()
    }

    override func layout() {
        super.layout()
        layoutTags()
    }

    private func layoutTags() {
        let width = max(bounds.width, 1)
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        for view in subviews {
            let size = view.intrinsicContentSize
            let tagWidth = min(size.width, width)
            if x > 0, x + tagWidth > width {
                x = 0
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            view.frame = NSRect(x: x, y: y, width: tagWidth, height: size.height)
            x += tagWidth + spacing
            lineHeight = max(lineHeight, size.height)
        }
        let height = subviews.isEmpty ? 0 : y + lineHeight
        if height != contentHeight {
            contentHeight = height
            invalidateIntrinsicContentSize()
            onHeightChange?(height)
        }
    }
}
