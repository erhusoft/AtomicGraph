import AppKit

/// The top card of the inspector: a group-colored symbol, the node name and its module and kind chips.
@MainActor
final class InspectorHeaderView: NSView {
    init(title: String, module: String, kind: String, color: NSColor, symbol: String, identifier: String) {
        super.init(frame: .zero)

        let badge = NSView()
        badge.wantsLayer = true
        badge.layer?.cornerRadius = 10
        badge.layer?.backgroundColor = color.withAlphaComponent(0.16).themed
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 16, weight: .semibold))
            ?? NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = color
        let name = NSTextField(wrappingLabelWithString: title)
        name.font = StudioTheme.font(15, .semibold)
        name.textColor = StudioTheme.textPrimary
        name.isSelectable = true
        let chips = NSStackView(views: [InspectorChip(module, color: color), InspectorChip(kind, color: StudioTheme.textSecondary)])
        chips.orientation = .horizontal
        chips.spacing = 6
        let idLabel = NSTextField(labelWithString: identifier)
        idLabel.font = StudioTheme.mono(10)
        idLabel.textColor = StudioTheme.textTertiary
        idLabel.lineBreakMode = .byTruncatingMiddle
        idLabel.isSelectable = true
        idLabel.toolTip = identifier
        for view in [badge, icon, name, chips, idLabel] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        idLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            badge.leadingAnchor.constraint(equalTo: leadingAnchor),
            badge.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            badge.widthAnchor.constraint(equalToConstant: 40),
            badge.heightAnchor.constraint(equalToConstant: 40),
            icon.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
            name.leadingAnchor.constraint(equalTo: badge.trailingAnchor, constant: 12),
            name.trailingAnchor.constraint(equalTo: trailingAnchor),
            name.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            chips.leadingAnchor.constraint(equalTo: name.leadingAnchor),
            chips.topAnchor.constraint(equalTo: name.bottomAnchor, constant: 6),
            chips.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            idLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            idLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            idLabel.topAnchor.constraint(greaterThanOrEqualTo: badge.bottomAnchor, constant: 10),
            idLabel.topAnchor.constraint(greaterThanOrEqualTo: chips.bottomAnchor, constant: 10),
            idLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// A small rounded tag.
@MainActor
final class InspectorChip: NSTextField {
    init(_ text: String, color: NSColor) {
        super.init(frame: .zero)
        stringValue = text
        isEditable = false
        isBordered = false
        drawsBackground = false
        font = StudioTheme.font(10.5, .semibold)
        textColor = color
        alignment = .center
        lineBreakMode = .byTruncatingTail
        wantsLayer = true
        layer?.cornerRadius = 5
        layer?.backgroundColor = color.withAlphaComponent(0.14).themed
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize {
        let size = super.intrinsicContentSize
        return NSSize(width: size.width + 12, height: 18)
    }
}

/// Metrics, a row for each.
@MainActor
final class InspectorStatsView: NSStackView {
    init(_ stats: [(value: String, caption: String)]) {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 0
        for stat in stats {
            let value = StudioTheme.label(stat.value, weight: .medium)
            value.font = StudioTheme.mono(12, .medium)
            let row = InspectorPropertyRow(stat.caption, value: value)
            addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// A row of a panel: a gray label at the left and its value at the right. A text field takes the room the label leaves.
@MainActor
final class InspectorPropertyRow: NSView {
    static let height: CGFloat = 28
    let title: String

    init(_ title: String, value: NSView, accessory: NSView? = nil) {
        self.title = title
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let label = StudioTheme.label(title, color: StudioTheme.textSecondary)
        label.toolTip = title
        label.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        let views = [label, value, accessory].compactMap { $0 }
        for view in views {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            view.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }
        let field = value as? FlowTextField
        field?.isRowValue = true
        // The text of a field is inset: it ends where the other rows' values do.
        let end = accessory?.leadingAnchor ?? trailingAnchor
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.5),
            field == nil ? value.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 8)
                : value.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 8),
            value.trailingAnchor.constraint(equalTo: end, constant: accessory == nil ? (field == nil ? 0 : 4) : -2),
        ])
        accessory?.trailingAnchor.constraint(equalTo: trailingAnchor).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// A full-width clickable row with a colored dot, a title and an optional trailing caption.
@MainActor
final class InspectorLinkButton: NSButton {
    private var hovering = false
    private var tracking: NSTrackingArea?

    /// The hover pill goes past the row, whose text lines up with the others.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 8) }

    init(title: String, caption: String?, color: NSColor, target: AnyObject, action: Selector) {
        super.init(frame: .zero)
        self.title = ""
        isBordered = false
        self.target = target
        self.action = action
        setAccessibilityLabel(title)
        wantsLayer = true
        layer?.cornerRadius = 6
        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3.5
        dot.layer?.backgroundColor = color.themed
        let name = StudioTheme.label(title, size: 12.5, weight: .medium)
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let views: [NSView] = [dot, name]
        for view in views {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        var constraints = [
            heightAnchor.constraint(equalToConstant: 26),
            dot.leadingAnchor.constraint(equalTo: leadingAnchor),
            dot.centerYAnchor.constraint(equalTo: centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 7),
            dot.heightAnchor.constraint(equalToConstant: 7),
            name.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 9),
            name.centerYAnchor.constraint(equalTo: centerYAnchor),
        ]
        if let caption {
            let detail = StudioTheme.label(caption, size: 10.5, color: StudioTheme.textTertiary)
            detail.font = StudioTheme.mono(10.5)
            detail.translatesAutoresizingMaskIntoConstraints = false
            addSubview(detail)
            constraints += [
                detail.trailingAnchor.constraint(equalTo: trailingAnchor),
                detail.centerYAnchor.constraint(equalTo: centerYAnchor),
                name.trailingAnchor.constraint(lessThanOrEqualTo: detail.leadingAnchor, constant: -8),
            ]
        } else {
            constraints.append(name.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor))
        }
        NSLayoutConstraint.activate(constraints)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        layer?.backgroundColor = StudioTheme.controlHover.themed
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        layer?.backgroundColor = nil
    }
}
