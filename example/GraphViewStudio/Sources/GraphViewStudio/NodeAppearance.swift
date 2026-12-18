import AppKit

enum NodeAppearance {
    static let presetColors = [
        (name: "Emerald Green", hex: "#2ECC71"),
        (name: "Red", hex: "#E74C3C"),
        (name: "Orange", hex: "#F5A623"),
        (name: "Teal", hex: "#16876D"),
        (name: "Blue", hex: "#3478F6"),
        (name: "Purple", hex: "#9B51E0"),
        (name: "Gray", hex: "#8E99AA"),
    ]
    static let presetSymbols = [
        ["cube.fill", "gearshape.fill", "puzzlepiece.fill", "bolt.fill", "tag.fill", "link"],
        ["cylinder.fill", "arrow.triangle.2.circlepath", "magnifyingglass", "wrench.and.screwdriver.fill", "doc.fill"],
    ]

    static func layer(for module: String) -> CallMapLayer {
        let hash = module.utf8.reduce(UInt64(14_695_981_039_346_656_037)) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
        return CallMapLayer.allCases[Int(hash % UInt64(CallMapLayer.allCases.count))]
    }

    static func color(from hex: String) -> NSColor? {
        guard hex.utf8.count == 7, hex.first == "#",
              hex.dropFirst().utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
              let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        return NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255,
                       green: CGFloat((value >> 8) & 255) / 255,
                       blue: CGFloat(value & 255) / 255, alpha: 1)
    }

    static func hex(from color: NSColor) throws -> String {
        guard let rgb = color.usingColorSpace(.sRGB),
              [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].allSatisfy({ (0...1).contains($0) }) else {
            throw ProjectMap.MapError.invalid("Choose a color representable in sRGB.")
        }
        return String(format: "#%02X%02X%02X", Int((rgb.redComponent * 255).rounded()),
                      Int((rgb.greenComponent * 255).rounded()), Int((rgb.blueComponent * 255).rounded()))
    }

    static func validate(colorHex: String?, symbolName: String?) throws {
        if let colorHex, color(from: colorHex) == nil {
            throw ProjectMap.MapError.invalid("The node color must be a hexadecimal RGB color such as #FF8800.")
        }
        if let symbolName, NSImage(systemSymbolName: symbolName, accessibilityDescription: nil) == nil {
            throw ProjectMap.MapError.invalid("The SF Symbol “\(symbolName)” is not available on this Mac.")
        }
    }
}
