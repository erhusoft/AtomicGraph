import AppKit

@MainActor
final class StudioMinimapView: NSView {
    private weak var canvas: CallMapCanvasView?

    init(canvas: CallMapCanvasView) {
        self.canvas = canvas
        super.init(frame: .zero)
        toolTip = "Click or drag to navigate the graph"
        setAccessibilityLabel("Graph minimap")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }

    private typealias Transform = (origin: NSPoint, scale: CGFloat, world: NSRect)

    /// The fitted transform, kept until the canvas content or the minimap's size changes.
    private var cachedTransform: (version: Int, size: NSSize, value: Transform?)?

    /// The nodes and edges as one image, kept until the canvas content, the size, the scale or the appearance changes:
    /// a canvas frame (every pan) redraws the minimap, which only has to move its viewport rectangle.
    private var cachedContent: (version: Int, size: NSSize, scale: CGFloat, appearance: NSAppearance.Name, image: CGImage?)?

    private var transform: Transform? {
        guard let canvas, bounds.width > 16, bounds.height > 16 else { return nil }
        if let cached = cachedTransform, cached.version == canvas.contentVersion, cached.size == bounds.size { return cached.value }
        let value = computeTransform(canvas)
        cachedTransform = (canvas.contentVersion, bounds.size, value)
        return value
    }

    private func computeTransform(_ canvas: CallMapCanvasView) -> Transform? {
        let nodes = canvas.visibleNodes
        guard let first = nodes.first else { return nil }
        let size = canvas.nodeWorldSize
        var world = NSRect(origin: first.position, size: size)
        for node in nodes.dropFirst() {
            world = world.union(NSRect(origin: node.position, size: size))
        }
        let scale = min((bounds.width - 16) / max(world.width, 1), (bounds.height - 16) / max(world.height, 1))
        let origin = NSPoint(x: (bounds.width - world.width * scale) / 2,
                             y: (bounds.height - world.height * scale) / 2)
        return (origin, scale, world)
    }

    func mapPoint(forWorld point: NSPoint) -> NSPoint? {
        guard let t = transform else { return nil }
        return NSPoint(x: t.origin.x + (point.x - t.world.minX) * t.scale,
                       y: t.origin.y + (point.y - t.world.minY) * t.scale)
    }

    func navigate(to point: NSPoint) {
        guard let canvas, let t = transform else { return }
        canvas.center(onWorld: NSPoint(x: t.world.minX + (point.x - t.origin.x) / t.scale,
                                       y: t.world.minY + (point.y - t.origin.y) / t.scale))
    }

    override func mouseDown(with event: NSEvent) { navigate(to: convert(event.locationInWindow, from: nil)) }
    override func mouseDragged(with event: NSEvent) { navigate(to: convert(event.locationInWindow, from: nil)) }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let background = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7)
        StudioTheme.panel.setFill()
        background.fill()
        StudioTheme.ink.withAlphaComponent(0.13).setStroke()
        background.stroke()
        guard let canvas, let t = transform, let context = NSGraphicsContext.current?.cgContext else { return }
        NSGraphicsContext.saveGraphicsState()
        background.addClip()
        func point(_ world: NSPoint) -> NSPoint {
            NSPoint(x: t.origin.x + (world.x - t.world.minX) * t.scale,
                    y: t.origin.y + (world.y - t.world.minY) * t.scale)
        }
        let scale = max(1, abs(context.userSpaceToDeviceSpaceTransform.a).rounded())
        let appearance = effectiveAppearance.name
        if let cached = cachedContent, cached.version == canvas.contentVersion, cached.size == bounds.size, cached.scale == scale,
           cached.appearance == appearance {
            drawContent(cached.image, in: context, scale: scale)
        } else {
            let image = renderContent(canvas, transform: t, scale: scale)
            cachedContent = (canvas.contentVersion, bounds.size, scale, appearance, image)
            drawContent(image, in: context, scale: scale)
        }
        let topLeft = canvas.viewToWorld(.zero)
        let bottomRight = canvas.viewToWorld(NSPoint(x: canvas.bounds.width, y: canvas.bounds.height))
        let origin = point(topLeft)
        let end = point(bottomRight)
        let viewport = NSRect(x: origin.x, y: origin.y, width: end.x - origin.x, height: end.y - origin.y)
        StudioTheme.ink.withAlphaComponent(0.4).setStroke()
        NSBezierPath(rect: viewport).stroke()
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawContent(_ image: CGImage?, in context: CGContext, scale: CGFloat) {
        guard let image else { return }
        context.saveGState()
        context.interpolationQuality = .none
        let size = NSSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: size))
        context.restoreGState()
    }

    /// Edges (center to center, in the color of their target) and then nodes (tinted rounded boxes), in view points.
    private func renderContent(_ canvas: CallMapCanvasView, transform t: Transform, scale: CGFloat) -> CGImage? {
        let width = Int((bounds.width * scale).rounded(.up)), height = Int((bounds.height * scale).rounded(.up))
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // Flipped, in view points, like the view.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        func point(_ world: NSPoint) -> NSPoint {
            NSPoint(x: t.origin.x + (world.x - t.world.minX) * t.scale,
                    y: t.origin.y + (world.y - t.world.minY) * t.scale)
        }
        let nodes = canvas.visibleNodes
        var byID: [String: Int] = [:]
        for (offset, node) in nodes.enumerated() where byID[node.id] == nil { byID[node.id] = offset }
        let size = canvas.nodeWorldSize
        // Resolved once per distinct color: system colors are slow to derive per edge.
        var resolved: [ObjectIdentifier: (source: NSColor, color: NSColor)] = [:]
        func resolve(_ color: NSColor) -> NSColor {
            if let hit = resolved[ObjectIdentifier(color)] { return hit.color }
            let value = color.usingColorSpace(.sRGB) ?? color
            resolved[ObjectIdentifier(color)] = (color, value)
            return value
        }
        let colors = nodes.map { resolve($0.color) }
        var raster = SoftwareRaster(bounds: bounds, scale: scale)
        var styleOfNode: [Int] = []
        styleOfNode.reserveCapacity(nodes.count)
        for color in colors { styleOfNode.append(raster.addStyle(color: color.withAlphaComponent(0.6), width: 0.8)) }
        for edge in canvas.edges {
            guard let from = byID[edge.from], let to = byID[edge.to] else { continue }
            let start = point(NSPoint(x: nodes[from].position.x + size.width / 2, y: nodes[from].position.y + size.height / 2))
            let end = point(NSPoint(x: nodes[to].position.x + size.width / 2, y: nodes[to].position.y + size.height / 2))
            raster.add(start, end, style: styleOfNode[to])
        }
        raster.draw(in: context)
        // Nodes in order. Every box has the same size, so each color's box (tinted fill, 1 pt outline) is rendered once
        // and stamped on whole device pixels: with thousands of overlapping boxes, filling and stroking a path per node
        // (or one path for many) is what made the minimap slow.
        let box = NSSize(width: max(2, size.width * t.scale), height: max(2, size.height * t.scale))
        var stamps: [ObjectIdentifier: (source: NSColor, image: CGImage?)] = [:]
        for (index, node) in nodes.enumerated() {
            let color = colors[index]
            let stamp: CGImage?
            if let cached = stamps[ObjectIdentifier(color)] {
                stamp = cached.image
            } else {
                stamp = Self.renderBox(box, color: color, scale: scale)
                stamps[ObjectIdentifier(color)] = (color, stamp)
            }
            guard let stamp else { continue }
            let position = point(node.position)
            // The stamp reaches one point beyond the box, for the outline.
            let origin = NSPoint(x: ((position.x - 1) * scale).rounded() / scale, y: ((position.y - 1) * scale).rounded() / scale)
            let stampSize = NSSize(width: CGFloat(stamp.width) / scale, height: CGFloat(stamp.height) / scale)
            context.saveGState()
            context.translateBy(x: origin.x, y: origin.y + stampSize.height)
            context.scaleBy(x: 1, y: -1)
            context.draw(stamp, in: CGRect(origin: .zero, size: stampSize))
            context.restoreGState()
        }
        return context.makeImage()
    }

    /// One node box: a rounded rectangle filled with the color at 35 % and outlined with it, with a point of margin.
    private static func renderBox(_ box: NSSize, color: NSColor, scale: CGFloat) -> CGImage? {
        let width = Int(((box.width + 2) * scale).rounded(.up)), height = Int(((box.height + 2) * scale).rounded(.up))
        guard width > 0, height > 0, width * height <= 4_000_000,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        let rect = CGRect(x: 1, y: 1, width: box.width, height: box.height)
        let radius = min(2, rect.width / 2, rect.height / 2)
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        context.addPath(path)
        context.setFillColor(color.withAlphaComponent(0.35).cgColor)
        context.fillPath()
        context.addPath(path)
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(1)
        context.strokePath()
        return context.makeImage()
    }
}
