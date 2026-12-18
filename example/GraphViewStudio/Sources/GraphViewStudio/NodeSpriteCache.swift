import AppKit

/// Pre-rendered node images (soft halo, glow and solid core), so a frame draws one image per node instead of filling
/// paths with thousands of overlapping ellipses under a shadow, which Core Graphics rasterizes in worse than linear time.
///
/// Radii are quantized on a logarithmic scale (6 % steps), so zooming and resizing nodes reuse the same few sprites;
/// each image is drawn at its own size, on whole device pixels. Sprites are rendered in sRGB as ``RasterSprite``s, so
/// a frame can stamp them in software (``SoftwareRaster``) and convert the color space once for the whole image.
@MainActor
final class NodeSpriteCache {
    struct Key: Hashable {
        let color: UInt32
        let dimmed: Bool
        let function: Bool
        let step: Int
        let scale: Int
        let shape: GraphNodeShape
        /// The 3D view's fog level (see ``draw3D(in:at:radius:color:colorKey:alpha:scale:)``); `-1` for the flat views.
        var fog = -1
    }

    /// Fog levels of the 3D sprites: the opacity is rounded to 1/32, a difference no one can see.
    static let fogLevels = 32

    static let step = 1.06
    private static let logStep = log(step)
    private var images: [Key: RasterSprite] = [:]
    private(set) var renderedCount = 0
    var count: Int { images.count }

    /// A color reduced to 8-bit sRGB, so equal colors share sprites.
    static func colorKey(_ color: NSColor) -> UInt32 {
        let rgb = color.usingColorSpace(.sRGB) ?? color
        let components = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent, rgb.alphaComponent]
            .map { UInt32(max(0, min(255, ($0 * 255).rounded()))) }
        return components[0] << 24 | components[1] << 16 | components[2] << 8 | components[3]
    }

    static func quantizedStep(_ radius: CGFloat) -> Int { Int((log(max(0.5, Double(radius))) / logStep).rounded()) }
    static func radius(forStep step: Int) -> CGFloat { CGFloat(pow(Self.step, Double(step))) }

    /// How far the sprite reaches from the node's center, for a core of `radius`.
    static func extent(radius: CGFloat, function: Bool, dimmed: Bool) -> CGFloat {
        let halo = radius * (function ? 2.1 : 2.6)
        return dimmed ? halo : max(halo, radius + glow(radius))
    }

    /// The glow's reach beyond the core: up to 10 pt for large nodes, less for small ones, so a tiny node does not
    /// blend a large mostly transparent square.
    static func glow(_ radius: CGFloat) -> CGFloat { min(10, 2 + radius * 1.4) }

    /// The sprite of one node, to stamp centered on it.
    func sprite(radius: CGFloat, color: NSColor, colorKey: UInt32, dimmed: Bool, function: Bool, scale: CGFloat,
                shape: GraphNodeShape = .circle) -> RasterSprite? {
        let key = Key(color: colorKey, dimmed: dimmed, function: function, step: Self.quantizedStep(radius), scale: Int(scale.rounded()),
                      shape: shape)
        return images[key] ?? render(key, color: color)
    }

    /// The sprite of one node of the 3D view: a halo 2.4 times the radius at `0.12 × alpha` and a core blended toward
    /// the canvas by `(1 - alpha) × 0.7`, instead of two ellipses filled per node and frame.
    func sprite3D(radius: CGFloat, color: NSColor, colorKey: UInt32, alpha: CGFloat, scale: CGFloat) -> RasterSprite? {
        let fog = Int((max(0, min(1, alpha)) * CGFloat(Self.fogLevels)).rounded())
        let key = Key(color: colorKey, dimmed: false, function: false, step: Self.quantizedStep(radius), scale: Int(scale.rounded()),
                      shape: .circle, fog: fog)
        return images[key] ?? render3D(key, color: color)
    }

    /// Draws one node into `context` with Core Graphics, centered on `point`.
    func draw(in context: CGContext, at point: CGPoint, radius: CGFloat, color: NSColor, colorKey: UInt32, dimmed: Bool,
              function: Bool, scale: CGFloat, shape: GraphNodeShape = .circle) {
        guard let image = sprite(radius: radius, color: color, colorKey: colorKey, dimmed: dimmed, function: function,
                                 scale: scale, shape: shape)?.image else { return }
        // At its own size and on whole device pixels, the image is copied instead of resampled: resampling 10 000
        // sprites a frame cost more than everything else drawn. The radius is off by under 3 % (the quantization).
        let pixelScale = max(1, scale.rounded())
        let size = CGFloat(image.width) / pixelScale
        let origin = CGPoint(x: ((point.x - size / 2) * pixelScale).rounded() / pixelScale,
                             y: ((point.y - size / 2) * pixelScale).rounded() / pixelScale)
        context.draw(image, in: CGRect(origin: origin, size: CGSize(width: size, height: size)))
    }

    private func render3D(_ key: Key, color: NSColor) -> RasterSprite? {
        if images.count > 4_000 { images.removeAll() }
        let radius = Self.radius(forStep: key.step)
        let alpha = CGFloat(key.fog) / CGFloat(Self.fogLevels)
        let halo = radius * 2.4
        let scale = CGFloat(max(1, key.scale))
        let pixels = max(1, Int((halo * 2 * scale).rounded(.up)))
        let sprite = RasterSprite(width: pixels, height: pixels) { context in
            let unit = CGFloat(pixels) / (halo * 2)
            context.scaleBy(x: unit, y: unit)
            context.setFillColor(color.withAlphaComponent(0.12 * alpha).cgColor)
            context.fillEllipse(in: CGRect(x: 0, y: 0, width: halo * 2, height: halo * 2))
            context.setFillColor(StudioTheme.blend(color, with: StudioTheme.canvas, (1 - alpha) * 0.7).cgColor)
            context.fillEllipse(in: CGRect(x: halo - radius, y: halo - radius, width: radius * 2, height: radius * 2))
        }
        images[key] = sprite
        renderedCount += 1
        return sprite
    }

    func removeAll() { images.removeAll() }

    /// The outline of a node's core: a circle, or a polygon inscribed in the same rectangle.
    static func path(_ shape: GraphNodeShape, in rect: CGRect) -> CGPath {
        let center = CGPoint(x: rect.midX, y: rect.midY), r = rect.width / 2
        func polygon(_ sides: Int, rotation: CGFloat, radius: CGFloat) -> CGPath {
            let path = CGMutablePath()
            for side in 0..<sides {
                let angle = rotation + CGFloat(side) * 2 * .pi / CGFloat(sides)
                let point = CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
                side == 0 ? path.move(to: point) : path.addLine(to: point)
            }
            path.closeSubpath()
            return path
        }
        switch shape {
        case .circle: return CGPath(ellipseIn: rect, transform: nil)
        case .square: return CGPath(roundedRect: rect.insetBy(dx: r * 0.1, dy: r * 0.1), cornerWidth: r * 0.2,
                                    cornerHeight: r * 0.2, transform: nil)
        case .diamond: return polygon(4, rotation: .pi / 2, radius: r * 1.1)
        case .hexagon: return polygon(6, rotation: 0, radius: r * 1.05)
        case .triangle: return polygon(3, rotation: .pi / 2, radius: r * 1.15)
        }
    }

    private func render(_ key: Key, color: NSColor) -> RasterSprite? {
        if images.count > 4_000 { images.removeAll() }
        let radius = Self.radius(forStep: key.step)
        let extent = Self.extent(radius: radius, function: key.function, dimmed: key.dimmed)
        let scale = CGFloat(max(1, key.scale))
        let pixels = max(1, Int((extent * 2 * scale).rounded(.up)))
        let sprite = RasterSprite(width: pixels, height: pixels) { context in
            let unit = CGFloat(pixels) / (extent * 2)
            context.scaleBy(x: unit, y: unit)
            let center = CGPoint(x: extent, y: extent)
            let halo = radius * (key.function ? 2.1 : 2.6)
            context.setFillColor(color.withAlphaComponent(key.dimmed ? 0.025 : 0.13).cgColor)
            context.fillEllipse(in: CGRect(x: center.x - halo, y: center.y - halo, width: halo * 2, height: halo * 2))
            let core = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            if key.dimmed {
                context.setFillColor(StudioTheme.blend(color, with: StudioTheme.canvas, 0.78).cgColor)
            } else {
                // Shadow blur is measured in device pixels, so it scales with the sprite's resolution.
                context.setShadow(offset: .zero, blur: Self.glow(radius) * 0.8 * scale, color: color.withAlphaComponent(0.75).cgColor)
                context.setFillColor(color.cgColor)
            }
            context.addPath(Self.path(key.shape, in: core))
            context.fillPath()
        }
        images[key] = sprite
        renderedCount += 1
        return sprite
    }
}
