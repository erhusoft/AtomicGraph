import AppKit

/// Shared visual language for GraphViewStudio: flat gray surfaces, light or dark, with a green accent.
@MainActor
enum StudioTheme {
    static func rgb(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: alpha)
    }

    /// A color with a light and a dark value, which follows the appearance it is drawn in.
    nonisolated static func dynamic(_ light: NSColor, _ dark: NSColor) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light }
    }

    private static func pair(_ light: UInt32, _ dark: UInt32, alpha: CGFloat = 1) -> NSColor {
        dynamic(rgb(light, alpha: alpha), rgb(dark, alpha: alpha))
    }

    /// A bright color for dark surfaces, deepened on light ones so it keeps its contrast.
    static func vivid(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
        let bright = rgb(hex, alpha: alpha)
        return dynamic(bright.blended(withFraction: 0.3, of: rgb(0x000000, alpha: alpha)) ?? bright, bright)
    }

    // Surfaces: a flat gray window with slightly raised panels, without borders between them.
    static let window = pair(0xEEEEEE, 0x333333)
    static let canvas = pair(0xEDEDED, 0x323232)
    static let sidebar = pair(0xF6F6F6, 0x222222)
    static let panel = pair(0xF7F7F7, 0x212121)
    /// The cards and nodes drawn on the canvas.
    static let node = pair(0xFCFCFC, 0x252525)
    static let control = pair(0xEBEBEB, 0x2D2D2D)
    static let controlHover = pair(0xE3E3E3, 0x383838)
    static let controlSelected = pair(0xFEFEFE, 0x444444)
    /// A tab at rest, over the window.
    static let tab = pair(0xE4E4E4, 0x3D3D3D)
    static let tabSelected = pair(0xFDFDFD, 0x202020)
    static let rowSelected = pair(0xDDEEE6, 0x1B3A2D)
    /// The color of faint overlays: black on light, white on dark.
    static let ink = dynamic(.black, .white)
    static let hairline = ink.withAlphaComponent(0.06)
    static let border = ink.withAlphaComponent(0.09)
    /// The lines between the side panels and the canvas.
    static let divider = pair(0xE0E0E0, 0x3E3E3E)
    /// The canvas is plain.
    static let gridDot = NSColor.clear

    // Text.
    static let textPrimary = pair(0x111111, 0xF1F1F1)
    static let textSecondary = pair(0x6B6B6B, 0xA6A6A6)
    static let textTertiary = pair(0x929292, 0x868686)

    // Accents.
    static let accent = pair(0x0F9D65, 0x14E08C)
    /// The accent behind white symbols: switches and chosen buttons.
    static let accentFill = pair(0x12A76C, 0x00B374)
    static let accentSoft = pair(0x0F9D65, 0x14E08C, alpha: 0.18)
    /// What the user adds to the design.
    static let pink = pair(0xE04ACB, 0xFF66DE)
    /// The blocks of an interaction: what it does, and what it depends on.
    static let actionBlock = pair(0xF4F1FF, 0x322A45)
    static let actionInk = pair(0x8E4BE8, 0xC79BFF)
    static let conditionBlock = pair(0xE6F5F8, 0x1F3941)
    static let conditionInk = pair(0x2C93B5, 0x6FD3EE)
    static let danger = pair(0xDC3D43, 0xF87171)

    /// The module colors of the graph.
    static let groupPalette: [NSColor] = [
        pair(0x0E9BC0, 0x22D3EE), // cyan
        pair(0x7C5CE6, 0xA78BFA), // violet
        pair(0xE8751A, 0xFB923C), // orange
        pair(0x16A34A, 0x4ADE80), // green
        pair(0xDB2F86, 0xF472B6), // pink
        pair(0x2F74E6, 0x60A5FA), // blue
        pair(0xC08A00, 0xFACC15), // yellow
        pair(0x0D9488, 0x2DD4BF), // teal
        pair(0xDC3B3B, 0xF87170), // red
        pair(0x9A3FE0, 0xC084FC), // purple
    ]

    static let neutralNode = pair(0x8E8E93, 0x8B8B92)

    /// Mixes two colors, in each look.
    static func blend(_ color: NSColor, with other: NSColor, _ amount: CGFloat) -> NSColor {
        func mixed(_ name: NSAppearance.Name) -> NSColor {
            var result = color
            NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
                result = color.usingColorSpace(.sRGB)?.blended(withFraction: amount, of: other.usingColorSpace(.sRGB) ?? other) ?? color
            }
            return result
        }
        return dynamic(mixed(.aqua), mixed(.darkAqua))
    }

    static func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        .systemFont(ofSize: size, weight: weight)
    }

    static func mono(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        .monospacedDigitSystemFont(ofSize: size, weight: weight)
    }

    /// Applies the floating-panel look (rounded, hairline border, soft shadow) to a layer-backed view.
    static func stylePanel(_ view: NSView, radius: CGFloat = 8, fill: NSColor = panel) {
        view.wantsLayer = true
        view.layer?.backgroundColor = fill.themed
        view.layer?.cornerRadius = radius
        view.layer?.borderWidth = 1
        view.layer?.borderColor = border.themed
        view.shadow = {
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.16)
            shadow.shadowBlurRadius = 10
            shadow.shadowOffset = NSSize(width: 0, height: -2)
            return shadow
        }()
    }

    /// Fills a floating panel with a flat color, under everything else in it.
    static func fill(_ view: NSView, with color: NSColor) {
        let background = NSView(frame: view.bounds)
        background.wantsLayer = true
        background.layer?.backgroundColor = color.themed
        background.autoresizingMask = [.width, .height]
        view.addSubview(background, positioned: .below, relativeTo: nil)
    }

    static func styleControl(_ view: NSView, radius: CGFloat = 7) {
        view.wantsLayer = true
        view.layer?.backgroundColor = control.themed
        view.layer?.cornerRadius = radius
    }

    static func sectionLabel(_ title: String) -> NSTextField {
        let label = NSTextField(labelWithString: sentence(title))
        label.font = font(12, .semibold)
        label.textColor = textPrimary
        label.identifier = sectionIdentifier
        return label
    }

    static let sectionIdentifier = NSUserInterfaceItemIdentifier("sectionTitle")

    /// A title written in capitals, as a sentence; any other is left as it is.
    static func sentence(_ title: String) -> String {
        let acronyms: Set<String> = ["URL", "ID", "UI", "3D"]
        let words = title.components(separatedBy: " ")
        guard words.contains(where: { $0.count > 1 && $0 == $0.uppercased() && $0 != $0.lowercased() && !acronyms.contains($0) }) else { return title }
        let text = words.map { $0 == $0.uppercased() && !acronyms.contains($0) ? $0.lowercased() : $0 }.joined(separator: " ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    static func label(_ text: String, size: CGFloat = 12, weight: NSFont.Weight = .regular,
                      color: NSColor = textPrimary) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = font(size, weight)
        label.textColor = color
        label.lineBreakMode = .byTruncatingTail
        return label
    }
}

extension StudioTheme {
    /// Dresses a view as one of the side panels' floating cards.
    static func styleCard(_ view: NSView) {
        view.identifier = NSUserInterfaceItemIdentifier("floatingCard")
        view.wantsLayer = true
        view.layer?.backgroundColor = sidebar.themed
        view.layer?.cornerRadius = 7
        view.layer?.masksToBounds = true
    }
}
