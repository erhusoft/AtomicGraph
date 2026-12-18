import AppKit

/// A flat color dot. The selected one gets a ring in its own color, separated by a small gap.
@MainActor
final class AppearanceColorSwatch: NSButton {
    static let size: CGFloat = 26
    let swatchColor: NSColor
    var isSelected = false {
        didSet {
            needsDisplay = true
            setAccessibilityValue(isSelected ? 1 : 0)
        }
    }

    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0) }
    override var intrinsicContentSize: NSSize { NSSize(width: Self.size, height: Self.size) }

    init(color: NSColor) {
        swatchColor = color
        super.init(frame: NSRect(x: 0, y: 0, width: Self.size, height: Self.size))
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        let circle = NSRect(x: bounds.midX - 9, y: bounds.midY - 9, width: 18, height: 18)
        swatchColor.setFill()
        NSBezierPath(ovalIn: circle).fill()
        if isSelected {
            swatchColor.setStroke()
            let ring = NSBezierPath(ovalIn: circle.insetBy(dx: -3.5, dy: -3.5))
            ring.lineWidth = 2
            ring.stroke()
        }
    }
}

/// A flat SF Symbol tile. Unselected symbols have no bezel; the selected one sits in a soft rounded square.
@MainActor
final class AppearanceSymbolButton: NSButton {
    static let size: CGFloat = 32
    var isSelected = false {
        didSet {
            contentTintColor = isSelected ? .labelColor : .secondaryLabelColor
            setAccessibilityValue(isSelected ? 1 : 0)
            needsDisplay = true
        }
    }
    private var isHovered = false {
        didSet { needsDisplay = true }
    }

    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0) }
    override var intrinsicContentSize: NSSize { NSSize(width: Self.size, height: Self.size) }

    init(symbolName: String) {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.size, height: Self.size))
        isBordered = false
        title = ""
        imagePosition = .imageOnly
        imageScaling = .scaleNone
        setButtonType(.momentaryChange)
        image = NSImage(systemSymbolName: symbolName, accessibilityDescription: symbolName)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
        isEnabled = image != nil
        contentTintColor = .secondaryLabelColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { isHovered = isEnabled }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func draw(_ dirtyRect: NSRect) {
        if isSelected || isHovered {
            let side = min(bounds.width, bounds.height, Self.size) - 2
            let square = NSRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
            let tile = NSBezierPath(roundedRect: square, xRadius: 7, yRadius: 7)
            NSColor.labelColor.withAlphaComponent(isSelected ? 0.10 : 0.05).setFill()
            tile.fill()
            if isSelected {
                NSColor.labelColor.withAlphaComponent(0.28).setStroke()
                tile.lineWidth = 1
                tile.stroke()
            }
        }
        super.draw(dirtyRect)
    }
}

/// A custom-color well drawn flat: "HEX" and a dot of the current color. Clicking opens the system color panel.
@MainActor
final class HexColorWell: NSColorWell {
    override var intrinsicContentSize: NSSize { NSSize(width: 50, height: 18) }
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0) }

    override func draw(_ dirtyRect: NSRect) {
        let dot = NSRect(x: bounds.maxX - 14, y: bounds.midY - 6, width: 12, height: 12)
        color.setFill()
        NSBezierPath(ovalIn: dot).fill()
        NSColor.labelColor.withAlphaComponent(isActive ? 0.8 : 0.25).setStroke()
        let ring = NSBezierPath(ovalIn: dot.insetBy(dx: -1.5, dy: -1.5))
        ring.lineWidth = 1
        ring.stroke()
        let text = NSAttributedString(string: "HEX", attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium),
            .foregroundColor: isActive ? NSColor.labelColor : NSColor.secondaryLabelColor,
        ])
        let size = text.size()
        text.draw(at: NSPoint(x: dot.minX - 6 - size.width, y: bounds.midY - size.height / 2))
    }
}

enum AppearanceControls {
    /// Rows of `perRow` equal cells that span the width they are given, so the grid fits narrow panels. The last row
    /// is padded with empty cells to keep the columns aligned.
    @MainActor
    static func grid(_ cells: [NSView], perRow: Int, rowHeight: CGFloat) -> NSStackView {
        let grid = NSStackView()
        grid.orientation = .vertical
        grid.alignment = .leading
        grid.spacing = 4
        for start in stride(from: 0, to: cells.count, by: perRow) {
            var items = Array(cells[start..<min(start + perRow, cells.count)])
            while items.count < perRow { items.append(NSView()) }
            let row = NSStackView(views: items)
            row.orientation = .horizontal
            row.distribution = .fillEqually
            row.spacing = 2
            grid.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: grid.widthAnchor).isActive = true
            row.heightAnchor.constraint(equalToConstant: rowHeight).isActive = true
        }
        return grid
    }

    @MainActor
    static func symbolGrid(_ buttons: [AppearanceSymbolButton]) -> NSStackView {
        grid(buttons, perRow: 6, rowHeight: AppearanceSymbolButton.size)
    }

    @MainActor
    static func colorRow(_ swatches: [AppearanceColorSwatch]) -> NSStackView {
        grid(swatches, perRow: max(swatches.count, 1), rowHeight: AppearanceColorSwatch.size)
    }

    /// "Emerald Green (#2ECC71)", or "Custom (#123456)" for a value outside the presets.
    static func colorCaption(_ hex: String) -> String {
        "\(NodeAppearance.presetColors.first(where: { $0.hex == hex.uppercased() })?.name ?? "Custom") (\(hex.uppercased()))"
    }
}

@MainActor
final class NodeAppearancePicker: NSStackView, NSSearchFieldDelegate {
    private let originalColorHex: String?
    private let originalSymbolName: String?
    private var selectedSymbolName: String?
    private var didChooseColor = false
    private let colorWell = HexColorWell()
    private let colorLabel = NSTextField(labelWithString: "")
    private let symbolSearch = NSSearchField()
    private let symbolRows = NSStackView()
    private let symbolLabel = NSTextField(labelWithString: "")
    private var swatches: [AppearanceColorSwatch] = []

    convenience init(existing: ProjectMap.Node?, defaultColor: NSColor) {
        self.init(colorHex: existing?.colorHex, symbolName: existing?.symbolName, defaultColor: defaultColor)
    }

    /// A picker for any appearance: a node's own, or a node type's (see ``NodeTypeEditorForm``).
    init(colorHex: String?, symbolName: String?, defaultColor: NSColor) {
        originalColorHex = colorHex
        originalSymbolName = symbolName
        selectedSymbolName = symbolName
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 6

        addArrangedSubview(sectionLabel("Color"))
        for (name, hex) in NodeAppearance.presetColors {
            guard let color = NodeAppearance.color(from: hex) else { continue }
            let swatch = AppearanceColorSwatch(color: color)
            swatch.identifier = NSUserInterfaceItemIdentifier("color:\(hex)")
            swatch.toolTip = "Choose \(name) (\(hex))"
            swatch.setAccessibilityLabel("Choose \(name) (\(hex))")
            swatch.target = self
            swatch.action = #selector(selectColor(_:))
            swatches.append(swatch)
        }
        let colorRow = AppearanceControls.colorRow(swatches)
        addArrangedSubview(colorRow)
        colorRow.widthAnchor.constraint(equalToConstant: CGFloat(swatches.count) * 34).isActive = true
        let captionRow = NSStackView()
        captionRow.orientation = .horizontal
        captionRow.alignment = .centerY
        captionRow.spacing = 6
        colorLabel.font = .systemFont(ofSize: 11)
        colorLabel.textColor = .secondaryLabelColor
        colorLabel.lineBreakMode = .byTruncatingTail
        colorLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        captionRow.addArrangedSubview(colorLabel)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        captionRow.addArrangedSubview(spacer)
        colorWell.identifier = NSUserInterfaceItemIdentifier("customColor")
        colorWell.setAccessibilityLabel("Custom node color")
        colorWell.toolTip = "Choose a custom color"
        colorWell.color = colorHex.flatMap(NodeAppearance.color(from:)) ?? defaultColor
        colorWell.target = self
        colorWell.action = #selector(selectCustomColor(_:))
        captionRow.addArrangedSubview(colorWell)
        addArrangedSubview(captionRow)
        captionRow.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        updateColorSelection()

        addArrangedSubview(sectionLabel("Symbol"))
        symbolSearch.identifier = NSUserInterfaceItemIdentifier("symbolSearch")
        symbolSearch.placeholderString = "Search symbols or enter an SF Symbol name"
        symbolSearch.delegate = self
        addArrangedSubview(symbolSearch)
        symbolSearch.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        symbolRows.orientation = .vertical
        symbolRows.alignment = .leading
        symbolRows.spacing = 6
        addArrangedSubview(symbolRows)
        symbolRows.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        symbolRows.heightAnchor.constraint(equalToConstant: 2 * AppearanceSymbolButton.size + 4).isActive = true
        let symbolInfo = NSStackView()
        symbolInfo.orientation = .horizontal
        symbolInfo.alignment = .centerY
        symbolInfo.spacing = 8
        symbolLabel.font = .systemFont(ofSize: 11)
        symbolLabel.textColor = .secondaryLabelColor
        symbolLabel.lineBreakMode = .byTruncatingTail
        symbolInfo.addArrangedSubview(symbolLabel)
        let defaultButton = NSButton(title: "Default", target: self, action: #selector(clearSymbol))
        defaultButton.identifier = NSUserInterfaceItemIdentifier("defaultSymbol")
        defaultButton.controlSize = .small
        symbolInfo.addArrangedSubview(defaultButton)
        addArrangedSubview(symbolInfo)
        symbolInfo.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        rebuildSymbols()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func selectedAppearance() throws -> (colorHex: String?, symbolName: String?) {
        let colorHex = didChooseColor ? try NodeAppearance.hex(from: colorWell.color) : originalColorHex
        let query = symbolSearch.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let symbolName = query.isEmpty ? selectedSymbolName : query
        try NodeAppearance.validate(colorHex: colorHex, symbolName: symbolName == originalSymbolName ? nil : symbolName)
        return (colorHex, symbolName)
    }

    func controlTextDidChange(_ notification: Notification) {
        rebuildSymbols()
    }

    private func sectionLabel(_ title: String) -> NSTextField {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 12, weight: .medium)
        return label
    }

    private func updateColorSelection() {
        do {
            let hex = try NodeAppearance.hex(from: colorWell.color)
            if didChooseColor || originalColorHex != nil {
                colorLabel.stringValue = AppearanceControls.colorCaption(hex)
            } else {
                colorLabel.stringValue = "Module color · \(hex)"
            }
            for swatch in swatches {
                swatch.isSelected = swatch.identifier?.rawValue == "color:\(hex)"
            }
        } catch {
            colorLabel.stringValue = "The selected color cannot be represented in sRGB."
            for swatch in swatches { swatch.isSelected = false }
        }
    }

    @objc private func selectColor(_ sender: AppearanceColorSwatch) {
        colorWell.color = sender.swatchColor
        didChooseColor = true
        updateColorSelection()
    }

    @objc private func selectCustomColor(_ sender: NSColorWell) {
        sender.color = sender.color.withAlphaComponent(1)
        didChooseColor = true
        updateColorSelection()
    }

    private func rebuildSymbols() {
        for row in symbolRows.arrangedSubviews {
            symbolRows.removeArrangedSubview(row)
            row.removeFromSuperview()
        }
        let query = symbolSearch.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        var symbols = NodeAppearance.presetSymbols.flatMap { $0 }
            .filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) }
        if !query.isEmpty, !symbols.contains(query),
           NSImage(systemSymbolName: query, accessibilityDescription: nil) != nil {
            symbols.append(query)
        }
        let buttons = symbols.map { name -> AppearanceSymbolButton in
            let control = AppearanceSymbolButton(symbolName: name)
            control.identifier = NSUserInterfaceItemIdentifier("symbol:\(name)")
            control.isSelected = selectedSymbolName == name
            control.target = self
            control.action = #selector(selectSymbol(_:))
            control.toolTip = control.isEnabled ? "Choose \(name)" : "\(name) is unavailable on this Mac"
            control.setAccessibilityLabel(control.toolTip)
            return control
        }
        let grid = AppearanceControls.symbolGrid(buttons)
        symbolRows.addArrangedSubview(grid)
        grid.widthAnchor.constraint(equalToConstant: 6 * 38).isActive = true
        if !query.isEmpty {
            symbolLabel.stringValue = symbols.isEmpty
                ? "No suggestions found. Enter a complete SF Symbol name."
                : "Select a suggestion or enter its complete name."
            symbolLabel.textColor = .secondaryLabelColor
        } else if let selectedSymbolName {
            let available = NSImage(systemSymbolName: selectedSymbolName, accessibilityDescription: nil) != nil
            symbolLabel.stringValue = available ? selectedSymbolName : "\(selectedSymbolName) is unavailable on this Mac."
            symbolLabel.textColor = available ? .secondaryLabelColor : .systemOrange
        } else {
            symbolLabel.stringValue = "Default symbol"
            symbolLabel.textColor = .secondaryLabelColor
        }
        symbolLabel.toolTip = symbolLabel.stringValue
    }

    @objc private func selectSymbol(_ sender: NSButton) {
        guard let identifier = sender.identifier?.rawValue, identifier.hasPrefix("symbol:") else { return }
        selectedSymbolName = String(identifier.dropFirst("symbol:".count))
        symbolSearch.stringValue = ""
        rebuildSymbols()
    }

    @objc private func clearSymbol() {
        selectedSymbolName = nil
        symbolSearch.stringValue = ""
        rebuildSymbols()
    }
}
