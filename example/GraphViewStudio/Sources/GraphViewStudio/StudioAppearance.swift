import AppKit

/// How the studio picks between its light and dark looks.
enum StudioAppearance: String, CaseIterable {
    case automatic, light, dark

    var title: String {
        switch self {
        case .automatic: "Automatic"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    var symbol: String {
        switch self {
        case .automatic: "a.circle"
        case .light: "sun.max"
        case .dark: "moon"
        }
    }
}

extension NSColor {
    /// The color as a layer takes it, in the studio's current look. A layer keeps a plain color, so the studio
    /// remembers where it came from to repaint it when the look changes.
    @MainActor
    var themed: CGColor { StudioTheme.layerColor(self) }
}

extension StudioTheme {
    static let appearanceKey = "studioAppearance"
    /// Posted after the look changes.
    static let appearanceDidChange = Notification.Name("StudioAppearanceDidChange")

    private(set) static var preference = StudioAppearance(rawValue: UserDefaults.standard.string(forKey: appearanceKey) ?? "") ?? .automatic
    private(set) static var isDark = preference == .automatic ? systemIsDark : preference == .dark
    /// The dynamic color behind each plain color given to a layer, by its components.
    private static var layerColors: [[CGFloat]: NSColor] = [:]
    /// Views that may be out of every window when the look changes, such as a closed popover's.
    private static let detachedRoots = NSHashTable<NSView>.weakObjects()
    private static var systemObserver: NSObjectProtocol?

    static var appearance: NSAppearance { NSAppearance(named: isDark ? .darkAqua : .aqua) ?? NSAppearance.currentDrawing() }

    private static var systemIsDark: Bool { UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark" }

    /// Follows the system's look while the preference is automatic.
    static func observeSystemAppearance() {
        guard systemObserver == nil else { return }
        systemObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                if preference == .automatic { setDark(systemIsDark) }
            }
        }
    }

    /// Keeps a view in the current look even while no window holds it.
    static func follow(_ view: NSView) {
        view.appearance = appearance
        detachedRoots.add(view)
    }

    /// Chooses the look of every window.
    static func choose(_ choice: StudioAppearance, persist: Bool = true) {
        preference = choice
        if persist { UserDefaults.standard.set(choice.rawValue, forKey: appearanceKey) }
        let wasDark = isDark
        setDark(choice == .automatic ? systemIsDark : choice == .dark)
        if wasDark == isDark { NotificationCenter.default.post(name: appearanceDidChange, object: nil) }
    }

    static func layerColor(_ color: NSColor) -> CGColor {
        var resolved = color.cgColor
        appearance.performAsCurrentDrawingAppearance { resolved = color.cgColor }
        layerColors[key(of: resolved)] = color
        return resolved
    }

    private static func key(of color: CGColor) -> [CGFloat] { color.components ?? [] }

    private static func setDark(_ dark: Bool) {
        guard dark != isDark else { return }
        isDark = dark
        let previous = layerColors
        layerColors = [:]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        var pending: [NSView] = detachedRoots.allObjects
        for window in NSApplication.shared.windows {
            window.appearance = appearance
            if let content = window.contentView { pending.append(content.superview ?? content) }
        }
        var seen: Set<ObjectIdentifier> = []
        while let view = pending.popLast() {
            guard seen.insert(ObjectIdentifier(view)).inserted else { continue }
            if view.appearance != nil { view.appearance = appearance }
            if let layer = view.layer {
                if let color = layer.backgroundColor.flatMap({ previous[key(of: $0)] }) { layer.backgroundColor = color.themed }
                if let color = layer.borderColor.flatMap({ previous[key(of: $0)] }) { layer.borderColor = color.themed }
            }
            view.needsDisplay = true
            pending.append(contentsOf: view.subviews)
        }
        CATransaction.commit()
        NotificationCenter.default.post(name: appearanceDidChange, object: nil)
    }
}

/// The row of three buttons that picks the look: automatic, light or dark.
@MainActor
final class AppearancePicker: NSStackView {
    private var buttons: [StudioAppearance: StudioTitlebarButton] = [:]

    init() {
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 2
        for choice in StudioAppearance.allCases {
            let button = StudioTitlebarButton(frame: .zero)
            if choice == .automatic {
                button.title = "A"
                button.imagePosition = .noImage
                button.font = StudioTheme.font(11.5, .medium)
            } else {
                button.image = NSImage(systemSymbolName: choice.symbol, accessibilityDescription: choice.title)?
                    .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
            }
            button.selectedBackgroundColor = StudioTheme.accentFill
            button.layer?.cornerRadius = 5
            button.identifier = NSUserInterfaceItemIdentifier("appearance.\(choice.rawValue)")
            button.toolTip = choice.title + " appearance"
            button.setAccessibilityLabel(choice.title + " appearance")
            button.target = self
            button.action = #selector(chosen(_:))
            button.widthAnchor.constraint(equalToConstant: 22).isActive = true
            button.heightAnchor.constraint(equalToConstant: 22).isActive = true
            buttons[choice] = button
            addArrangedSubview(button)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(update), name: StudioTheme.appearanceDidChange, object: nil)
        update()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func update() {
        for (choice, button) in buttons {
            button.isSelected = choice == StudioTheme.preference
            button.contentTintColor = button.isSelected ? .white : StudioTheme.textPrimary
        }
    }

    @objc private func chosen(_ sender: NSButton) {
        guard let choice = buttons.first(where: { $0.value === sender })?.key else { return }
        StudioTheme.choose(choice)
    }
}
