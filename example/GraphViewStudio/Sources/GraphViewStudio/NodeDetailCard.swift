import AppKit

/// Where the floating detail card goes: docked to the top trailing corner of the graph area, as tall as the area,
/// so long details use the window's height.
enum NodeDetailCardPlacement {
    static let margin: CGFloat = 12

    /// The card's frame inside `bounds`, inset by ``margin``; a narrow area narrows the card.
    /// - Parameter flipped: whether `bounds` grows downwards. A full-height card fills the same rectangle either way;
    ///   the parameter keeps call sites honest if the card ever stops filling the height.
    static func docked(width: CGFloat, in bounds: NSRect, flipped: Bool) -> NSRect {
        let area = bounds.insetBy(dx: margin, dy: margin)
        let cardWidth = min(width, max(0, area.width))
        return NSRect(x: area.maxX - cardWidth, y: area.minY, width: cardWidth, height: max(0, area.height))
    }
}

/// A translucent card with the selected node's details, floating over the canvas. Its content is built by the same
/// code as the inspector panel, into ``stack``.
@MainActor
final class NodeDetailCard: NSVisualEffectView {
    static let width: CGFloat = 300
    let stack = NSStackView()
    var onClose: (() -> Void)?
    /// Called when the card shows or hides, so the graph can keep Fit clear of it.
    var onVisibilityChanged: ((Bool) -> Void)?

    override var isHidden: Bool {
        didSet { if isHidden != oldValue { onVisibilityChanged?(!isHidden) } }
    }
    private let scroll = StudioScrollView()
    private let document = FlippedDocumentView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .popover
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        StudioTheme.fill(self, with: StudioTheme.sidebar)
        setAccessibilityLabel("Node details")
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        scroll.documentView = document
        // The scroller starts below the close button.
        scroll.scrollerInsets = NSEdgeInsets(top: 30, left: 0, bottom: 4, right: 0)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let close = ForceGraphIconButton(symbol: "xmark", label: "Close details", target: self, action: #selector(closeTapped))
        addSubview(scroll)
        addSubview(close)
        NSLayoutConstraint.activate([
            close.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            close.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            scroll.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: document.topAnchor),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Every label in the card, for tests and accessibility.
    var text: String {
        var parts: [String] = []
        var pending: [NSView] = [stack]
        while let view = pending.popLast() {
            if let field = view as? NSTextField, !field.stringValue.isEmpty { parts.append(field.stringValue) }
            pending.append(contentsOf: view.subviews.reversed())
        }
        return parts.joined(separator: "\n")
    }

    @objc private func closeTapped() { onClose?() }
}

private final class FlippedDocumentView: NSView {
    override var isFlipped: Bool { true }
}
